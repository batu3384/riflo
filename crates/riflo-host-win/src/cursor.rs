//! Windows imleç konum izleyici — GetCursorPos polling, wire normalize 0-65535.
//! macOS CursorTracker ile aynı sözleşme: top-left origin, sanal ekran genişliği.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

#[cfg(windows)]
use windows::Win32::Foundation::POINT;
#[cfg(windows)]
use windows::Win32::UI::WindowsAndMessaging::{
    GetCursorPos, GetSystemMetrics, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN,
    SM_YVIRTUALSCREEN,
};

/// İmleç konumunu 30Hz'de poll edip değişimde callback çağırır.
/// Sanal ekran (tüm monitörler) üzerinden normalize eder — multi-monitor tutarlılığı.
pub struct CursorTracker {
    last_x: i32,
    last_y: i32,
}

impl Default for CursorTracker {
    fn default() -> Self {
        Self::new()
    }
}

impl CursorTracker {
    pub fn new() -> Self {
        Self { last_x: -1, last_y: -1 }
    }

    /// Mevcut imleç konumunu normalize 0-65535 aralığında döner — okuma başarısızsa None.
    pub fn poll_normalized(&mut self) -> Option<(i32, i32)> {
        let (x, y, w, h) = virtual_screen_pos()?;
        if w <= 0 || h <= 0 {
            return None;
        }
        let normalized_x = ((x as f64) / (w as f64) * 65535.0) as i32;
        let normalized_y = ((y as f64) / (h as f64) * 65535.0) as i32;
        if normalized_x == self.last_x && normalized_y == self.last_y {
            return None;
        }
        self.last_x = normalized_x;
        self.last_y = normalized_y;
        Some((normalized_x, normalized_y))
    }
}

/// İmleç konumunu sanal ekran koordinatına çevirir: (x, y, genişlik, yükseklik).
/// Sanal ekran top-left'i negatif olabilir — offset düzeltilir.
#[cfg(windows)]
fn virtual_screen_pos() -> Option<(i32, i32, i32, i32)> {
    unsafe {
        let mut point = POINT::default();
        GetCursorPos(&mut point).ok()?;
        let vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
        let vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
        let vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        Some((point.x - vx, point.y - vy, vw, vh))
    }
}

#[cfg(not(windows))]
fn virtual_screen_pos() -> Option<(i32, i32, i32, i32)> {
    None
}

/// 30Hz cursor gönderim döngüsü — tokio task'i olarak çalışır.
/// Değişim yoksa gönderim yapılmaz (loop prevention CursorTracker içinde).
#[cfg(all(windows, feature = "net-session"))]
pub async fn run_cursor_loop(
    session: Arc<riflo_net::HostSession>,
    stop: Arc<AtomicBool>,
) {
    let mut tracker = CursorTracker::new();
    let mut shape_capture = CursorShapeCapture::new();
    while !stop.load(Ordering::Relaxed) {
        // shape degisimi: once bitmap (client cache'e alsın), sonra ref —
        // sira onemli: ref bitmap'ten once gelirse client cache miss atlar
        if let Some(shape) = shape_capture.poll() {
            let hash = shape.hash;
            let _ = session
                .send_cursor_update(riflo_protocol::InputMessage::CursorBitmap {
                    hash,
                    hotspot_x: shape.hotspot_x,
                    hotspot_y: shape.hotspot_y,
                    width: shape.width,
                    height: shape.height,
                    rgba: shape.rgba,
                })
                .await;
            let _ = session
                .send_cursor_update(riflo_protocol::InputMessage::CursorShapeRef { hash })
                .await;
        }
        if let Some((x, y)) = tracker.poll_normalized() {
            let _ = session
                .send_cursor_update(riflo_protocol::InputMessage::CursorPosition { x, y })
                .await;
        }
        tokio::time::sleep(std::time::Duration::from_millis(33)).await;
    }
}

/// İmleç şekil yakalama sonucu — rgba + hotspot + hash.
pub struct CursorShape {
    pub hash: u64,
    pub hotspot_x: i16,
    pub hotspot_y: i16,
    pub width: u16,
    pub height: u16,
    pub rgba: Vec<u8>,
}

/// hcursor değişimini izler; yeni şekil yakalandığında Some döner.
/// Aynı cursor'da None — client cache'i hash ile vurur (CursorShapeRef).
#[cfg(windows)]
pub struct CursorShapeCapture {
    last_cursor: isize,
}

#[cfg(windows)]
impl Default for CursorShapeCapture {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(windows)]
impl CursorShapeCapture {
    pub const fn new() -> Self {
        Self { last_cursor: 0 }
    }

    /// Mevcut cursor'un shape'ini çıkarır; öncekiyle aynı handle ise None.
    pub fn poll(&mut self) -> Option<CursorShape> {
        use windows::Win32::UI::WindowsAndMessaging::{
            CURSORINFO, GetCursorInfo, CURSOR_SHOWING,
        };
        unsafe {
            let mut info = CURSORINFO {
                cbSize: std::mem::size_of::<CURSORINFO>() as u32,
                ..Default::default()
            };
            GetCursorInfo(&mut info).ok()?;
            if info.flags != CURSOR_SHOWING {
                return None;
            }
            let handle = info.hCursor.0 as isize;
            if handle == 0 || handle == self.last_cursor {
                return None;
            }
            let shape = extract_cursor_bitmap(info.hCursor)?;
            self.last_cursor = handle;
            Some(shape)
        }
    }
}

#[cfg(windows)]
fn extract_cursor_bitmap(
    hcursor: windows::Win32::UI::WindowsAndMessaging::HCURSOR,
) -> Option<CursorShape> {
    use windows::Win32::Graphics::Gdi::{
        BITMAP, CreateCompatibleDC, DeleteDC, DeleteObject, GetDIBits, GetObjectW,
        SelectObject, BITMAPINFO, BITMAPINFOHEADER, DIB_RGB_COLORS, BI_RGB,
    };
    use windows::Win32::UI::WindowsAndMessaging::{GetIconInfo, ICONINFO};
    unsafe {
        let mut icon_info = ICONINFO::default();
        GetIconInfo(windows::Win32::UI::WindowsAndMessaging::HICON(hcursor.0), &mut icon_info).ok()?;
        let hotspot_x = icon_info.xHotspot as i16;
        let hotspot_y = icon_info.yHotspot as i16;

        // boyut: color bitmap varsa ondan, yoksa mask (cift yukseklik — yariya duser)
        let mut bmp = BITMAP::default();
        let source = if !icon_info.hbmColor.is_invalid() {
            icon_info.hbmColor
        } else {
            icon_info.hbmMask
        };
        if GetObjectW(windows::Win32::Graphics::Gdi::HGDIOBJ(source.0), std::mem::size_of::<BITMAP>() as i32, Some(&mut bmp as *mut _ as *mut _)) == 0 {
            if !icon_info.hbmColor.is_invalid() { let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmColor.0)); }
            if !icon_info.hbmMask.is_invalid() { let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmMask.0)); }
            return None;
        }
        let (width, height) = if icon_info.hbmColor.is_invalid() {
            (bmp.bmWidth as u16, (bmp.bmHeight / 2).max(1) as u16)
        } else {
            (bmp.bmWidth as u16, bmp.bmHeight as u16)
        };
        if width == 0 || height == 0 || width > 256 || height > 256 {
            if !icon_info.hbmColor.is_invalid() { let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmColor.0)); }
            if !icon_info.hbmMask.is_invalid() { let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmMask.0)); }
            return None;
        }

        let w = width as usize;
        let h = height as usize;
        let mut rgba = vec![0u8; w * h * 4];

        if !icon_info.hbmColor.is_invalid() {
            // color bitmap: 32bpp alpha — dogrudan oku, BGRA->RGBA cevir
            let hdc = CreateCompatibleDC(None);
            let old = SelectObject(hdc, windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmColor.0));
            let mut bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: w as i32,
                    biHeight: -(h as i32), // top-down
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bgra = vec![0u8; w * h * 4];
            let lines = GetDIBits(hdc, icon_info.hbmColor, 0, h as u32, Some(bgra.as_mut_ptr() as *mut _), &mut bmi, DIB_RGB_COLORS);
            SelectObject(hdc, old);
            let _ = DeleteDC(hdc);
            if lines == 0 {
                let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmColor.0));
                if !icon_info.hbmMask.is_invalid() { let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmMask.0)); }
                return None;
            }
            for px in 0..(w * h) {
                let b = bgra[px * 4];
                let g = bgra[px * 4 + 1];
                let r = bgra[px * 4 + 2];
                let a = bgra[px * 4 + 3];
                // bazi cursorlar alpha=0 birakir — saydam olmayan renkli pikseli opak say
                let opaque_fallback = a == 0 && (r != 0 || g != 0 || b != 0);
                rgba[px * 4] = r;
                rgba[px * 4 + 1] = g;
                rgba[px * 4 + 2] = b;
                rgba[px * 4 + 3] = if opaque_fallback { 255 } else { a };
            }
            let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmColor.0));
        } else {
            // monochrome: AND/XOR mask cift yukseklikte — (0,0) siyah, (0,1) beyaz,
            // (1,0) saydam, (1,1) invert (yaklasik beyaz sayilir)
            let hdc = CreateCompatibleDC(None);
            let old = SelectObject(hdc, windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmMask.0));
            let mut bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: w as i32,
                    biHeight: -(h as i32 * 2),
                    biPlanes: 1,
                    biBitCount: 1,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let row_bytes = ((w + 31) / 32) * 4;
            let mut bits = vec![0u8; row_bytes * h * 2];
            GetDIBits(hdc, icon_info.hbmMask, 0, (h * 2) as u32, Some(bits.as_mut_ptr() as *mut _), &mut bmi, DIB_RGB_COLORS);
            SelectObject(hdc, old);
            let _ = DeleteDC(hdc);
            for y in 0..h {
                for x in 0..w {
                    let byte_idx = y * row_bytes + x / 8;
                    let bit = 7 - (x % 8);
                    let and_bit = (bits[byte_idx] >> bit) & 1;
                    let xor_idx = (y + h) * row_bytes + x / 8;
                    let xor_bit = (bits[xor_idx] >> bit) & 1;
                    let px = (y * w + x) * 4;
                    match (and_bit, xor_bit) {
                        (0, 0) => { rgba[px + 3] = 255; } // siyah opak
                        (0, 1) => { rgba[px] = 255; rgba[px + 1] = 255; rgba[px + 2] = 255; rgba[px + 3] = 255; } // beyaz opak
                        (1, 1) => { rgba[px] = 255; rgba[px + 1] = 255; rgba[px + 2] = 255; rgba[px + 3] = 128; } // invert ~ yarim beyaz
                        _ => {} // saydam
                    }
                }
            }
        }
        if !icon_info.hbmMask.is_invalid() { let _ = DeleteObject(windows::Win32::Graphics::Gdi::HGDIOBJ(icon_info.hbmMask.0)); }

        // fnv-1a hash — hafif ve yeterli (client cache anahtari)
        let mut hash: u64 = 0xcbf29ce484222325;
        for byte in &rgba {
            hash ^= u64::from(*byte);
            hash = hash.wrapping_mul(0x100000001b3);
        }
        hash ^= u64::from(hotspot_x as u16) | (u64::from(hotspot_y as u16) << 16);
        Some(CursorShape { hash, hotspot_x, hotspot_y, width, height, rgba })
    }
}

#[cfg(not(windows))]
pub struct CursorShapeCapture;

#[cfg(not(windows))]
pub struct CursorShape {
    pub hash: u64,
    pub hotspot_x: i16,
    pub hotspot_y: i16,
    pub width: u16,
    pub height: u16,
    pub rgba: Vec<u8>,
}

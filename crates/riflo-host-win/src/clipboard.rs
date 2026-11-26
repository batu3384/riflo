//! Windows pano entegrasyonu — metin odaklı, sequence number polling.
//! macOS ClipboardSync ile aynı sözleşme: değişimi poll ile yakala, loop prevention
//! son uygulanan uzak metinle.

use crate::error::HostError;

#[cfg(windows)]
use windows::Win32::Foundation::{HANDLE, HGLOBAL};
#[cfg(windows)]
#[cfg(windows)]
// windows crate CF_UNICODETEXT sabitini expose etmiyor — Win32 degeri 13
#[cfg(windows)]
const CF_UNICODETEXT: u32 = 13;

use windows::Win32::System::DataExchange::{
    CloseClipboard, GetClipboardData, GetClipboardSequenceNumber, IsClipboardFormatAvailable,
    OpenClipboard, SetClipboardData, EmptyClipboard,
};
#[cfg(windows)]
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};

/// Pano içeriği — metin ya da PNG görsel baytları.
#[cfg(windows)]
pub enum ClipboardContent {
    Text(String),
    Png(Vec<u8>),
}

/// "PNG" kayıtlı pano formatı — Chrome/Office/Firefox'un kullandığı de-facto standart.
/// Format id process başına bir kez alınır; CF_DIB dönüşümü şimdilik kapsam dışı.
#[cfg(windows)]
fn png_format() -> Option<u32> {
    use windows::Win32::System::DataExchange::RegisterClipboardFormatW;
    use windows::core::w;
    static FORMAT: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
    // 0 hata demektir — geçersiz formatla yazma denemesi yapılmaz
    match *FORMAT.get_or_init(|| unsafe { RegisterClipboardFormatW(w!("PNG")) }) {
        0 => None,
        id => Some(id),
    }
}

/// Windows panosu — thread-local kullanım; clipboard zaten serialized system resource.
#[cfg(windows)]
pub struct ClipboardSync {
    last_sequence: u32,
    last_applied_remote: Option<String>,
    last_applied_remote_png: Option<Vec<u8>>,
}

#[cfg(windows)]
impl Default for ClipboardSync {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(windows)]
impl ClipboardSync {
    pub fn new() -> Self {
        let seq = unsafe { GetClipboardSequenceNumber() };
        Self {
            last_sequence: seq,
            last_applied_remote: None,
            last_applied_remote_png: None,
        }
    }

    /// Pano değiştiyse yeni içeriği döner — yoksa None. Görsel metinden önceliklidir
    /// (kullanıcının kopyaladığı odur). Uzaktan uygulananla aynıysa loop prevention: bildirmez.
    pub fn poll_local_change(&mut self) -> Option<ClipboardContent> {
        let seq = unsafe { GetClipboardSequenceNumber() };
        if seq == self.last_sequence {
            return None;
        }
        self.last_sequence = seq;
        if let Some(png) = read_clipboard_png() {
            if !png.is_empty() && self.last_applied_remote_png.as_deref() != Some(png.as_slice()) {
                return Some(ClipboardContent::Png(png));
            }
        }
        let text = read_clipboard_text().ok()?;
        if text.is_empty() {
            return None;
        }
        if self.last_applied_remote.as_deref() == Some(text.as_str()) {
            return None;
        }
        Some(ClipboardContent::Text(text))
    }

    /// Uzak içeriği panoya uygular — sonraki poll'da loop prevention için saklar.
    pub fn apply_remote(&mut self, content: &ClipboardContent) -> Result<(), HostError> {
        match content {
            ClipboardContent::Text(text) => {
                self.last_applied_remote = Some(text.clone());
                write_clipboard_text(text)?;
            }
            ClipboardContent::Png(png) => {
                self.last_applied_remote_png = Some(png.clone());
                write_clipboard_png(png)?;
            }
        }
        self.last_sequence = unsafe { GetClipboardSequenceNumber() };
        Ok(())
    }
}

#[cfg(windows)]
fn read_clipboard_text() -> Result<String, HostError> {
    unsafe {
        if IsClipboardFormatAvailable(CF_UNICODETEXT).is_err() {
            return Err(HostError::Clipboard("unicode format yok".into()));
        }
        OpenClipboard(None)
            .map_err(|err| HostError::Clipboard(format!("open: {err}")))?;
        let result = (|| {
            let handle = GetClipboardData(CF_UNICODETEXT)
                .map_err(|err| HostError::Clipboard(format!("get data: {err}")))?;
            let hmem = HGLOBAL(handle.0);
            if hmem.is_invalid() {
                return Err(HostError::Clipboard("bos handle".into()));
            }
            let ptr = GlobalLock(hmem);
            if ptr.is_null() {
                return Err(HostError::Clipboard("lock basarisiz".into()));
            }
            let mut len = 0usize;
            let wide = ptr as *const u16;
            while *wide.add(len) != 0 {
                len += 1;
            }
            let slice = std::slice::from_raw_parts(wide, len);
            let text = String::from_utf16_lossy(slice);
            let _ = GlobalUnlock(hmem);
            Ok(text)
        })();
        let _ = CloseClipboard();
        result
    }
}

#[cfg(windows)]
fn write_clipboard_text(text: &str) -> Result<(), HostError> {
    let wide: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();
    let byte_len = wide.len() * 2;
    unsafe {
        OpenClipboard(None)
            .map_err(|err| HostError::Clipboard(format!("open: {err}")))?;
        let result = (|| {
            EmptyClipboard().map_err(|err| HostError::Clipboard(format!("empty: {err}")))?;
            let mem = GlobalAlloc(GMEM_MOVEABLE, byte_len)
                .map_err(|err| HostError::Clipboard(format!("alloc: {err}")))?;
            let ptr = GlobalLock(mem);
            if ptr.is_null() {
                return Err(HostError::Clipboard("lock basarisiz".into()));
            }
            std::ptr::copy_nonoverlapping(wide.as_ptr(), ptr as *mut u16, wide.len());
            let _ = GlobalUnlock(mem);
            // SetClipboardData basarili olursa sahiplik sisteme gecer — free etmiyoruz
            SetClipboardData(CF_UNICODETEXT, Some(HANDLE(mem.0)))
                .map_err(|err| HostError::Clipboard(format!("set data: {err}")))?;
            Ok(())
        })();
        let _ = CloseClipboard();
        result
    }
}

#[cfg(windows)]
fn read_clipboard_raw(format: u32) -> Option<Vec<u8>> {
    use windows::Win32::System::Memory::GlobalSize;
    unsafe {
        if IsClipboardFormatAvailable(format).is_err() {
            return None;
        }
        OpenClipboard(None).ok()?;
        let result = (|| {
            let handle = GetClipboardData(format).ok()?;
            let hmem = HGLOBAL(handle.0);
            if hmem.is_invalid() {
                return None;
            }
            let size = GlobalSize(hmem);
            let ptr = GlobalLock(hmem);
            if ptr.is_null() || size == 0 {
                return None;
            }
            let bytes = std::slice::from_raw_parts(ptr as *const u8, size).to_vec();
            let _ = GlobalUnlock(hmem);
            Some(bytes)
        })();
        let _ = CloseClipboard();
        result
    }
}

#[cfg(windows)]
fn read_clipboard_png() -> Option<Vec<u8>> {
    read_clipboard_raw(png_format()?)
}

#[cfg(windows)]
fn write_clipboard_png(png: &[u8]) -> Result<(), HostError> {
    let format = png_format().ok_or_else(|| HostError::Clipboard("png format yok".into()))?;
    unsafe {
        OpenClipboard(None)
            .map_err(|err| HostError::Clipboard(format!("open: {err}")))?;
        let result = (|| {
            EmptyClipboard().map_err(|err| HostError::Clipboard(format!("empty: {err}")))?;
            let mem = GlobalAlloc(GMEM_MOVEABLE, png.len())
                .map_err(|err| HostError::Clipboard(format!("alloc: {err}")))?;
            let ptr = GlobalLock(mem);
            if ptr.is_null() {
                return Err(HostError::Clipboard("lock basarisiz".into()));
            }
            std::ptr::copy_nonoverlapping(png.as_ptr(), ptr as *mut u8, png.len());
            let _ = GlobalUnlock(mem);
            // SetClipboardData basarili olursa sahiplik sisteme gecer — free etmiyoruz
            SetClipboardData(format, Some(HANDLE(mem.0)))
                .map_err(|err| HostError::Clipboard(format!("set data: {err}")))?;
            Ok(())
        })();
        let _ = CloseClipboard();
        result
    }
}

#[cfg(not(windows))]
pub struct ClipboardSync;

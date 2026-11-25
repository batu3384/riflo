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
    while !stop.load(Ordering::Relaxed) {
        if let Some((x, y)) = tracker.poll_normalized() {
            let _ = session
                .send_cursor_update(riflo_protocol::InputMessage::CursorPosition { x, y })
                .await;
        }
        tokio::time::sleep(std::time::Duration::from_millis(33)).await;
    }
}

//! Gizlilik modu: uzaktan kontrol sırasında yerel ekranları karartan
//! tıklama-geçirgen siyah katman. macOS PrivacyShield ile aynı model:
//! - WS_EX_TRANSPARENT | WS_EX_LAYERED → fare olayları alttaki pencerelere geçer,
//!   uzaktan enjekte edilen input normal çalışır
//! - WDA_EXCLUDEFROMCAPTURE → katman yakalamaya dahil olmaz, istemci masaüstünü
//!   normal görmeye devam eder (yalnızca yerel izleyici siyah görür)

#![cfg(windows)]

use windows::Win32::Foundation::{HINSTANCE, HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::Graphics::Gdi::{CreateSolidBrush, HBRUSH};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::w;

/// Katman pencereleri tray thread'ine aittir — mesaj pompası orada döner.
/// Çoklu monitörü tek pencereyle kaplamak için sanal ekran sınırları kullanılır.
static mut SHIELD_HWND: usize = 0;

pub fn show() {
    unsafe {
        if SHIELD_HWND != 0 {
            return;
        }
        let instance = HINSTANCE::default();
        let class = w!("RifloPrivacyShield");
        let wc = WNDCLASSW {
            lpfnWndProc: Some(shield_proc),
            lpszClassName: class,
            // siyah arka plan — WM_ERASEBKGND ile boyanır
            hbrBackground: HBRUSH(CreateSolidBrush(windows::Win32::Foundation::COLORREF(0)).0),
            ..Default::default()
        };
        let _ = RegisterClassW(&wc);

        let x = GetSystemMetrics(SM_XVIRTUALSCREEN);
        let y = GetSystemMetrics(SM_YVIRTUALSCREEN);
        let w = GetSystemMetrics(SM_CXVIRTUALSCREEN);
        let h = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        let hwnd = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW,
            class,
            w!(""),
            WS_POPUP,
            x,
            y,
            w,
            h,
            None,
            None,
            Some(instance),
            None,
        );
        if hwnd.is_err() {
            return;
        }
        let hwnd = hwnd.unwrap_or_default();
        // katmanı tüm yakalama API'lerinden çıkar — DXGI duplication dahil;
        // desteklenmeyen eski Windows'ta sessizce devam (istemci de siyah görür,
        // görünür hata — sessiz sızıntıdan iyidir)
        use windows::Win32::UI::WindowsAndMessaging::WDA_EXCLUDEFROMCAPTURE;
        let _ = SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
        let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        SHIELD_HWND = hwnd.0 as usize;
    }
}

pub fn hide() {
    unsafe {
        if SHIELD_HWND != 0 {
            let _ = DestroyWindow(HWND(SHIELD_HWND as *mut _));
            SHIELD_HWND = 0;
        }
    }
}

extern "system" fn shield_proc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    unsafe {
        if msg == WM_ERASEBKGND {
            return LRESULT(1);
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }
}

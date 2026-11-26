//! Eşleştirme QR penceresi — owner-drawn, modal değil: tepsi menüsü çalışmaya
//! devam ederken kod ekranda kalır. Başlık PIN'i gösterir, gövde QR'ı çizer.

#![cfg(windows)]

use std::sync::Mutex;

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::w;

struct QrState {
    modules: Vec<bool>,
    width: u32,
}

static QR_STATE: Mutex<Option<QrState>> = Mutex::new(None);
static mut QR_HWND: Option<HWND> = None;

/// QR + PIN penceresini gösterir; zaten açıksa içeriği güncelleyip öne getirir.
/// `payload` riflo://pair?... bağlantısı — telefon kamerası bunu okutur.
pub fn show(pin: &str, payload: &str) {
    let code = match qrcode::QrCode::new(payload.as_bytes()) {
        Ok(code) => code,
        Err(_) => return,
    };
    let width = code.width() as u32;
    let modules: Vec<bool> = code.to_colors().iter().map(|c| *c == qrcode::Color::Dark).collect();
    if let Ok(mut guard) = QR_STATE.lock() {
        *guard = Some(QrState { modules, width });
    }

    unsafe {
        if let Some(hwnd) = QR_HWND {
            if IsWindow(Some(hwnd)).as_bool() {
                let _ = InvalidateRect(Some(hwnd), None, true);
                let _ = SetWindowTextW(hwnd, &windows::core::HSTRING::from(format!("Riflo eşleştirme — kod: {pin}")));
                let _ = SetForegroundWindow(hwnd);
                return;
            }
        }

        let class_name = w!("RifloPairingWindow");
        let wc = WNDCLASSW {
            lpfnWndProc: Some(qr_wndproc),
            lpszClassName: class_name,
            hbrBackground: HBRUSH(GetStockObject(WHITE_BRUSH).0),
            ..Default::default()
        };
        RegisterClassW(&wc);

        // QR ~37 modül tipik; kenar payıyla 320px + başlık çubuğu
        let size = 360;
        let hwnd = CreateWindowExW(
            WS_EX_TOPMOST,
            class_name,
            &windows::core::HSTRING::from(format!("Riflo eşleştirme — kod: {pin}")),
            WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_VISIBLE,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            size,
            size,
            None,
            None,
            None,
            None,
        );
        if let Ok(hwnd) = hwnd {
            QR_HWND = Some(hwnd);
        }
    }
}

pub fn close_if_open() {
    unsafe {
        if let Some(hwnd) = QR_HWND {
            if IsWindow(Some(hwnd)).as_bool() {
                let _ = DestroyWindow(hwnd);
            }
            QR_HWND = None;
        }
    }
}

unsafe extern "system" fn qr_wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    unsafe {
        match msg {
            WM_PAINT => {
                let mut ps = PAINTSTRUCT::default();
                let hdc = BeginPaint(hwnd, &mut ps);
                let mut client = RECT::default();
                let _ = GetClientRect(hwnd, &mut client);
                let cw = client.right - client.left;
                let ch = client.bottom - client.top;

                if let Ok(guard) = QR_STATE.lock() {
                    if let Some(state) = guard.as_ref() {
                        let n = state.width as i32;
                        let quiet = 2; // sessiz bölge — tarayıcılar için beyaz çerçeve
                        let total = n + quiet * 2;
                        let cell = (cw.min(ch) / total).max(1);
                        let ox = (cw - cell * total) / 2 + cell * quiet;
                        let oy = (ch - cell * total) / 2 + cell * quiet;
                        let brush = HBRUSH(GetStockObject(BLACK_BRUSH).0);
                        for y in 0..n {
                            for x in 0..n {
                                if state.modules[(y * n + x) as usize] {
                                    let rect = RECT {
                                        left: ox + x * cell,
                                        top: oy + y * cell,
                                        right: ox + (x + 1) * cell,
                                        bottom: oy + (y + 1) * cell,
                                    };
                                    FillRect(hdc, &rect, brush);
                                }
                            }
                        }
                    }
                }
                let _ = EndPaint(hwnd, &ps);
                LRESULT(0)
            }
            WM_DESTROY => {
                QR_HWND = None;
                LRESULT(0)
            }
            _ => DefWindowProcW(hwnd, msg, wparam, lparam),
        }
    }
}

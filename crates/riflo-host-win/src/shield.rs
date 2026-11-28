//! Gizlilik modu: uzaktan kontrol sırasında yerel ekranları karartan
//! tıklama-geçirgen siyah katman. Legacy winapp shield.rs semantiği korunur:
//! - WS_EX_TRANSPARENT | WS_EX_LAYERED → fare olayları alttaki pencerelere geçer,
//!   uzaktan enjekte edilen input normal çalışır (bilinçli click-through)
//! - WDA_EXCLUDEFROMCAPTURE → katman yakalamaya dahil olmaz; uzak istemci gerçek
//!   masaüstünü görmeye devam eder, yalnızca fiziksel izleyici siyah görür
//!
//! HWND thread-affinity gereksinimi için pencere yalnızca bu modülün özel
//! mesaj-pompalı thread'inde oluşturulur ve yıkılır. Köprü/UI thread'leri yalnızca
//! show/hide komutu gönderir.

#![cfg(windows)]

use std::sync::OnceLock;
use std::sync::mpsc::{Sender, channel};

use windows::Win32::Foundation::{HINSTANCE, HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::Graphics::Gdi::{CreateSolidBrush, HBRUSH};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::w;

use crate::{HostError, Result};

#[derive(Clone, Copy)]
enum ShieldCommand {
    Show,
    Hide,
}

struct ShieldThreadState {
    hwnd: Option<HWND>,
    class_registered: bool,
}

impl ShieldThreadState {
    const fn new() -> Self {
        Self {
            hwnd: None,
            class_registered: false,
        }
    }

    fn show(&mut self) {
        if self.hwnd.is_some() {
            return;
        }
        unsafe {
            let instance = HINSTANCE::default();
            let class = w!("RifloPrivacyShield");
            if !self.class_registered {
                let wc = WNDCLASSW {
                    lpfnWndProc: Some(shield_proc),
                    lpszClassName: class,
                    // Siyah arka plan WM_ERASEBKGND ile boyanır. Brush class ömrünce
                    // yaşar; thread process ömrünce kaldığı için ek lifecycle gerekmez.
                    hbrBackground: HBRUSH(
                        CreateSolidBrush(windows::Win32::Foundation::COLORREF(0)).0,
                    ),
                    ..Default::default()
                };
                let _ = RegisterClassW(&wc);
                self.class_registered = true;
            }

            let x = GetSystemMetrics(SM_XVIRTUALSCREEN);
            let y = GetSystemMetrics(SM_YVIRTUALSCREEN);
            let width = GetSystemMetrics(SM_CXVIRTUALSCREEN);
            let height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
            let hwnd = CreateWindowExW(
                WS_EX_TOPMOST | WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW,
                class,
                w!(""),
                WS_POPUP,
                x,
                y,
                width,
                height,
                None,
                None,
                Some(instance),
                None,
            );
            let Ok(hwnd) = hwnd else {
                return;
            };
            // Katmanı tüm yakalama API'lerinden çıkar — DXGI duplication dahil.
            // Eski/desteklemeyen Windows'ta hata legacy'deki gibi görünür davranışa
            // düşer (uzak istemci de siyah görür); sessiz sızıntıdan iyidir.
            let _ = SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            self.hwnd = Some(hwnd);
        }
    }

    fn hide(&mut self) {
        if let Some(hwnd) = self.hwnd.take() {
            unsafe {
                let _ = DestroyWindow(hwnd);
            }
        }
    }
}

fn shield_thread_main(rx: std::sync::mpsc::Receiver<ShieldCommand>) {
    let mut state = ShieldThreadState::new();
    loop {
        // Komutlar önce uygulanır; ardından pencereye ait mesajlar sahibi thread'de
        // işlenir. mpsc Win32 kuyruğunu uyandırmadığı için bekleme bounded tutulur.
        while let Ok(command) = rx.try_recv() {
            match command {
                ShieldCommand::Show => state.show(),
                ShieldCommand::Hide => state.hide(),
            }
        }
        unsafe {
            let _ = MsgWaitForMultipleObjectsEx(None, 25, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
            let mut msg = MSG::default();
            while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
    }
}

fn command_sender() -> Result<&'static Sender<ShieldCommand>> {
    static SENDER: OnceLock<std::result::Result<Sender<ShieldCommand>, String>> = OnceLock::new();
    let result = SENDER.get_or_init(|| {
        let (tx, rx) = channel();
        std::thread::Builder::new()
            .name("riflo-privacy-shield".to_string())
            .spawn(move || shield_thread_main(rx))
            .map(|_| tx)
            .map_err(|err| err.to_string())
    });
    match result {
        Ok(tx) => Ok(tx),
        Err(err) => Err(HostError::Shield(format!(
            "shield thread başlatılamadı: {err}"
        ))),
    }
}

/// Katmanı gösterir; tekrarlı çağrı idempotenttir. Gerçek CreateWindow işi
/// shield thread'inde yapılır — HWND thread-affinity bu yüzden doğal sağlanır.
pub fn show() -> Result<()> {
    command_sender()?
        .send(ShieldCommand::Show)
        .map_err(|_| HostError::Shield("shield thread komut alamıyor".into()))
}

/// Katmanı gizler; zaten kapalıysa no-op.
pub fn hide() -> Result<()> {
    command_sender()?
        .send(ShieldCommand::Hide)
        .map_err(|_| HostError::Shield("shield thread komut alamıyor".into()))
}

extern "system" fn shield_proc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    unsafe {
        if msg == WM_ERASEBKGND {
            return LRESULT(1);
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }
}

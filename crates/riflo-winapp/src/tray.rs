//! Sistem tepsisi: eşleştirme kodu gösterimi, uzaktan erişim anahtarı, çıkış.
//! tray-icon crate'i Windows'ta çağıran thread'in mesaj kuyruğunu kullanır —
//! ana thread burada standart Win32 mesaj döngüsünü döner.

use std::sync::Arc;
use std::sync::atomic::Ordering;

use tray_icon::TrayIconBuilder;
use tray_icon::menu::{Menu, MenuEvent, MenuItem};

use crate::host::HostState;

/// Tray ana döngüsü — bu fonksiyon hiç dönmeyen Win32 mesaj pompasıdır.
pub fn run(state: Arc<HostState>, device_name: String) -> ! {
    let menu = Menu::new();
    let show_pin = MenuItem::new("Eşleştirme kodu göster", true, None);
    let toggle_access = MenuItem::new("Uzaktan erişim açık", true, None);
    let quit = MenuItem::new("Çıkış", true, None);
    let _ = menu.append_items(&[&show_pin, &toggle_access, &quit]);

    // v1 simgesi: düz vurgu renginde 32x32 kare — gerçek .ico varlığı faz 2'de
    let mut rgba = Vec::with_capacity(32 * 32 * 4);
    for y in 0..32u32 {
        for x in 0..32u32 {
            let edge = x < 2 || y < 2 || x >= 30 || y >= 30;
            rgba.extend_from_slice(if edge {
                &[0, 0, 0, 0]
            } else {
                &[80, 120, 255, 255]
            });
        }
    }
    let icon = tray_icon::Icon::from_rgba(rgba, 32, 32).expect("tray icon");

    let tooltip = format!("Riflo — {device_name}");
    let _tray = TrayIconBuilder::new()
        .with_menu(Box::new(menu))
        .with_tooltip(&tooltip)
        .with_icon(icon)
        .build()
        .expect("tray icon build");

    let pin_id = show_pin.id().clone();
    let access_id = toggle_access.id().clone();
    let quit_id = quit.id().clone();

    loop {
        // menü olaylarını işle — channel non-blocking; mesaj pompasıyla dönüşümlü
        while let Ok(event) = MenuEvent::receiver().try_recv() {
            if event.id == pin_id {
                // tek kullanımlık, 120 sn ömürlü — macOS ile aynı güvenlik parametreleri
                match state.pairing.arm(120) {
                    Ok(pin) => show_pin_messagebox(&pin),
                    Err(_) => show_pin_messagebox("kod üretilemedi"),
                }
            } else if event.id == access_id {
                let enabled = !state.remote_access.load(Ordering::Relaxed);
                state.remote_access.store(enabled, Ordering::Relaxed);
                toggle_access.set_text(if enabled {
                    "Uzaktan erişim açık"
                } else {
                    "Uzaktan erişim kapalı"
                });
            } else if event.id == quit_id {
                state.stop.store(true, Ordering::Relaxed);
                std::process::exit(0);
            }
        }
        pump_messages();
    }
}

/// Bir tur Win32 mesaj pompası — tray simgesi tıklamaları ancak mesajlar
/// işlenirse teslim edilir. 100ms bekleme ile CPU yakmadan menü kanalını dinler.
#[cfg(windows)]
fn pump_messages() {
    use windows::Win32::UI::WindowsAndMessaging::{
        DispatchMessageW, MSG, MsgWaitForMultipleObjectsEx, PM_REMOVE, PeekMessageW,
        QS_ALLINPUT, TranslateMessage, MWMO_INPUTAVAILABLE,
    };
    unsafe {
        // kısa bekleme: yeni mesaj gelirse hemen uyanır, yoksa 100ms uyur
        let _ = MsgWaitForMultipleObjectsEx(None, 100, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        let mut msg = MSG::default();
        while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}

#[cfg(not(windows))]
fn pump_messages() {
    std::thread::sleep(std::time::Duration::from_millis(100));
}

/// Eşleştirme PIN'ini MessageBox ile gösterir.
/// İlk bağlantı akışı: kullanıcı tray menüsünde "Eşleştirme kodu göster"e basar,
/// PIN üretilir ve bu diyalogda görünür.
#[cfg(windows)]
pub fn show_pin_messagebox(pin: &str) {
    use windows::Win32::UI::WindowsAndMessaging::{MB_ICONINFORMATION, MB_OK, MessageBoxW};
    use windows::core::w;
    let text: Vec<u16> = format!(
        "Riflo eşleştirme kodu: {pin}\n\nBu kodu bağlanmak isteyen cihaza girin.\nKod 2 dakika geçerlidir ve tek kullanımlıktır."
    )
    .encode_utf16()
    .chain(std::iter::once(0))
    .collect();
    unsafe {
        MessageBoxW(
            None,
            windows::core::PCWSTR(text.as_ptr()),
            w!("Riflo — Yeni cihaz ekle"),
            MB_OK | MB_ICONINFORMATION,
        );
    }
}

#[cfg(not(windows))]
pub fn show_pin_messagebox(pin: &str) {
    eprintln!("eşleştirme kodu: {pin}");
}

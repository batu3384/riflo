//! Sistem tepsisi: eşleştirme kodu, uzaktan erişim/onay/otomatik başlatma anahtarları,
//! aktif oturum uyarısı ve bağlantı kesme.
//! tray-icon crate'i Windows'ta çağıran thread'in mesaj kuyruğunu kullanır —
//! ana thread burada standart Win32 mesaj döngüsünü döner.

use std::sync::Arc;
use std::sync::atomic::Ordering;

use tray_icon::TrayIconBuilder;
use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem};

use crate::host::HostState;

/// Tray ana döngüsü — bu fonksiyon hiç dönmeyen Win32 mesaj pompasıdır.
pub fn run(state: Arc<HostState>, device_name: String) -> ! {
    let menu = Menu::new();
    let status = MenuItem::new("Kontrol eden yok", false, None);
    let kill_all = MenuItem::new("Tüm bağlantıları kes", false, None);
    let show_pin = MenuItem::new("Eşleştirme kodu göster", true, None);
    let access = CheckMenuItem::new("Uzaktan erişim", true, true, None);
    let approval = CheckMenuItem::new("Her bağlantıda onay iste", true, false, None);
    let autostart = CheckMenuItem::new("Windows ile başlat", true, crate::autostart::is_enabled(), None);
    let quit = MenuItem::new("Çıkış", true, None);
    let _ = menu.append_items(&[&status, &kill_all, &show_pin, &access, &approval, &autostart, &quit]);

    // v1 simgesi: düz vurgu renginde 32x32 kare — gerçek .ico varlığı faz 2'de
    let icon_idle = solid_icon([80, 120, 255, 255]);
    // oturum varken: turuncu — kullanıcı bir bakışta kontrol edildiğini görür
    let icon_active = solid_icon([255, 150, 40, 255]);

    let tooltip = format!("Riflo — {device_name}");
    let tray = TrayIconBuilder::new()
        .with_menu(Box::new(menu))
        .with_tooltip(&tooltip)
        .with_icon(icon_idle.clone())
        .build()
        .expect("tray icon build");

    let kill_id = kill_all.id().clone();
    let pin_id = show_pin.id().clone();
    let access_id = access.id().clone();
    let approval_id = approval.id().clone();
    let autostart_id = autostart.id().clone();
    let quit_id = quit.id().clone();

    let mut shown_session_count = usize::MAX;
    loop {
        // oturum sayısı değiştiyse durum satırını, simgeyi ve kes düğmesini güncelle
        let count = state.active_session_count();
        if count != shown_session_count {
            shown_session_count = count;
            status.set_text(if count == 0 {
                "Kontrol eden yok".to_string()
            } else {
                format!("⚠ {count} cihaz bu PC'yi kontrol ediyor")
            });
            kill_all.set_enabled(count > 0);
            let _ = tray.set_icon(Some(if count > 0 {
                icon_active.clone()
            } else {
                icon_idle.clone()
            }));
        }

        // menü olaylarını işle — channel non-blocking; mesaj pompasıyla dönüşümlü
        while let Ok(event) = MenuEvent::receiver().try_recv() {
            if event.id == pin_id {
                // her basışta yeni PIN — diyalogda görünen her zaman geçerli koddur
                // (arm eski PIN'i geçersiz kılar; PinStatus'tan PIN geri okunamaz)
                let pin = state.pairing.arm(120).unwrap_or_else(|_| "kod üretilemedi".into());
                show_pin_messagebox(&pin);
            } else if event.id == kill_id {
                state.terminate_all_sessions();
            } else if event.id == access_id {
                let enabled = !state.remote_access.load(Ordering::Relaxed);
                state.remote_access.store(enabled, Ordering::Relaxed);
                access.set_checked(enabled);
            } else if event.id == approval_id {
                let required = !state.require_approval.load(Ordering::Relaxed);
                state.require_approval.store(required, Ordering::Relaxed);
                approval.set_checked(required);
            } else if event.id == autostart_id {
                let enabled = !crate::autostart::is_enabled();
                crate::autostart::set_enabled(enabled);
                autostart.set_checked(enabled);
            } else if event.id == quit_id {
                state.stop.store(true, Ordering::Relaxed);
                std::process::exit(0);
            }
        }
        pump_messages();
    }
}

fn solid_icon(color: [u8; 4]) -> tray_icon::Icon {
    let mut rgba = Vec::with_capacity(32 * 32 * 4);
    for y in 0..32u32 {
        for x in 0..32u32 {
            let edge = x < 2 || y < 2 || x >= 30 || y >= 30;
            rgba.extend_from_slice(if edge { &[0, 0, 0, 0] } else { &color });
        }
    }
    tray_icon::Icon::from_rgba(rgba, 32, 32).expect("tray icon")
}

/// Bir tur Win32 mesaj pompası — tray simgesi tıklamaları ancak mesajlar
/// işlenirse teslim edilir. 100ms bekleme ile CPU yakmadan menü kanalını dinler.
#[cfg(windows)]
fn pump_messages() {
    use windows::Win32::UI::WindowsAndMessaging::{
        DispatchMessageW, MSG, MWMO_INPUTAVAILABLE, MsgWaitForMultipleObjectsEx, PM_REMOVE,
        PeekMessageW, QS_ALLINPUT, TranslateMessage,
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

/// Bağlantı onayı diyaloğu — kendi thread'inde çağrılır (bloklar).
/// MB_SYSTEMMODAL + MB_TOPMOST: kullanıcı ne yapıyor olursa olsun görür.
#[cfg(windows)]
pub fn ask_approval_messagebox(peer_label: &str) -> bool {
    use windows::Win32::UI::WindowsAndMessaging::{
        IDYES, MB_ICONWARNING, MB_SYSTEMMODAL, MB_TOPMOST, MB_YESNO, MessageBoxW,
    };
    use windows::core::w;
    let text: Vec<u16> = format!(
        "\"{peer_label}\" bu bilgisayara uzaktan bağlanmak istiyor.\n\nİzin verilsin mi?"
    )
    .encode_utf16()
    .chain(std::iter::once(0))
    .collect();
    unsafe {
        MessageBoxW(
            None,
            windows::core::PCWSTR(text.as_ptr()),
            w!("Riflo — Bağlantı isteği"),
            MB_YESNO | MB_ICONWARNING | MB_SYSTEMMODAL | MB_TOPMOST,
        ) == IDYES
    }
}

#[cfg(not(windows))]
pub fn show_pin_messagebox(pin: &str) {
    eprintln!("eşleştirme kodu: {pin}");
}

#[cfg(not(windows))]
pub fn ask_approval_messagebox(_peer_label: &str) -> bool {
    false
}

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
    crate::l10n::load();
    let menu = Menu::new();
    let status = MenuItem::new(crate::l10n::s("Kontrol eden yok"), false, None);
    let kill_all = MenuItem::new(crate::l10n::s("Tüm bağlantıları kes"), false, None);
    let show_pin = MenuItem::new(crate::l10n::s("Eşleştirme kodu göster"), true, None);
    let access = CheckMenuItem::new(crate::l10n::s("Uzaktan erişim"), true, true, None);
    let approval = CheckMenuItem::new(crate::l10n::s("Her bağlantıda onay iste"), true, false, None);
    let privacy = CheckMenuItem::new(crate::l10n::s("Bağlantı sırasında ekranı karart"), true, false, None);
    let autostart = CheckMenuItem::new(
        &crate::l10n::s("Windows ile başlat"),
        true,
        crate::autostart::is_enabled(),
        None,
    );
    let show_window = MenuItem::new(crate::l10n::s("Pencereyi aç"), true, None);
    let quit = MenuItem::new(crate::l10n::s("Çıkış"), true, None);
    let lang_tr = CheckMenuItem::new("Türkçe", true, !crate::l10n::is_en(), None);
    let lang_en = CheckMenuItem::new("English", true, crate::l10n::is_en(), None);
    let _ = menu.append_items(&[
        &show_window, &status, &kill_all, &show_pin, &access, &approval, &privacy, &autostart, &lang_tr, &lang_en, &quit,
    ]);

    let icon_idle = app_icon(false);
    // oturum varken yeşil nokta rozeti — kullanıcı bir bakışta kontrol edildiğini görür
    let icon_active = app_icon(true);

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
    let privacy_id = privacy.id().clone();
    let autostart_id = autostart.id().clone();
    let quit_id = quit.id().clone();
    let show_window_id = show_window.id().clone();
    let lang_tr_id = lang_tr.id().clone();
    let lang_en_id = lang_en.id().clone();

    let mut shown_session_count = usize::MAX;
    loop {
        // oturum sayısı değiştiyse durum satırını, simgeyi ve kes düğmesini güncelle
        let count = state.active_session_count();
        // webui ayar toggles'i count degisiminden bagimsiz aninda uygulanir
        if crate::shared::PRIVACY_TOGGLED.swap(false, Ordering::Relaxed) {
            if state.privacy_shield.load(Ordering::Relaxed) && count > 0 {
                crate::shield::show();
            } else {
                crate::shield::hide();
            }
        }
        if count != shown_session_count {
            shown_session_count = count;
            // kontrol edilirken ekran uyanık kalsın — uyuyan ekran DXGI duplication'ı
            // dondurur ve uzaktan kilitli/kapalı ekran görünür; oturum bitince sistem
            // güç politikası normale döner
            unsafe {
                use windows::Win32::System::Power::{
                    ES_CONTINUOUS, ES_DISPLAY_REQUIRED, ES_SYSTEM_REQUIRED, EXECUTION_STATE,
                    SetThreadExecutionState,
                };
                let flags: EXECUTION_STATE = if count > 0 {
                    EXECUTION_STATE(ES_CONTINUOUS.0 | ES_DISPLAY_REQUIRED.0 | ES_SYSTEM_REQUIRED.0)
                } else {
                    ES_CONTINUOUS
                };
                let _ = SetThreadExecutionState(flags);
            }
            // gizlilik modu açıksa oturum varken yerel ekran karartılır
            if state.privacy_shield.load(Ordering::Relaxed) {
                if count > 0 {
                    crate::shield::show();
                } else {
                    crate::shield::hide();
                }
            }
            status.set_text(if count == 0 {
                crate::l10n::s("Kontrol eden yok")
            } else {
                crate::l10n::f("⚠ {count} cihaz bu PC'yi kontrol ediyor", count)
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
            if event.id == show_window_id {
                crate::shared::SHOW_WINDOW.store(true, Ordering::Relaxed);
                continue;
            }
            if event.id == pin_id {
                if state.pairing.pin_status() == riflo_net::PairingPinStatus::Exhausted {
                    show_pairing_locked();
                    continue;
                }
                // geçerli PIN varken aynısı gösterilir — yenisi eskiyi geçersiz
                // kılardı; kullanıcı ekrandaki kodu giremeden ezilmesin (U4)
                let pin = {
                    let mut cache = state.pin_cache.lock().unwrap();
                    let fresh = cache
                        .as_ref()
                        .map(|(_, at)| at.elapsed() < std::time::Duration::from_secs(105))
                        .unwrap_or(false);
                    if fresh {
                        cache.as_ref().unwrap().0.clone()
                    } else {
                        let pin = state.pairing.arm(120).unwrap_or_else(|_| "------".into());
                        *cache = Some((pin.clone(), std::time::Instant::now()));
                        pin
                    }
                };
                let ip = lan_ipv4().unwrap_or_else(|| "0.0.0.0".into());
                let payload = format!(
                    "riflo://pair?v=1&id={}&pin={}&ip={}&port={}",
                    state.self_peer_id, pin, ip, state.self_udp_port
                );
                crate::qrwindow::show(&pin, &payload);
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
            } else if event.id == privacy_id {
                let enabled = !state.privacy_shield.load(Ordering::Relaxed);
                state.privacy_shield.store(enabled, Ordering::Relaxed);
                crate::settings::set_bool("privacy_shield", enabled);
                privacy.set_checked(enabled);
                if enabled {
                    if state.active_session_count() > 0 {
                        crate::shield::show();
                    }
                } else {
                    crate::shield::hide();
                }
            } else if event.id == autostart_id {
                let enabled = !crate::autostart::is_enabled();
                crate::autostart::set_enabled(enabled);
                autostart.set_checked(enabled);
            } else if event.id == lang_tr_id || event.id == lang_en_id {
                let en = event.id == lang_en_id;
                crate::l10n::persist_pref(if en { 2 } else { 1 });
                lang_tr.set_checked(!en);
                lang_en.set_checked(en);
                // menü metinleri yeni dilde tazelenir
                kill_all.set_text(crate::l10n::s("Tüm bağlantıları kes"));
                show_pin.set_text(crate::l10n::s("Eşleştirme kodu göster"));
                access.set_text(crate::l10n::s("Uzaktan erişim"));
                approval.set_text(crate::l10n::s("Her bağlantıda onay iste"));
                autostart.set_text(crate::l10n::s("Windows ile başlat"));
                quit.set_text(crate::l10n::s("Çıkış"));
                shown_session_count = usize::MAX;
            } else if event.id == quit_id {
                state.stop.store(true, Ordering::Relaxed);
                std::process::exit(0);
            }
        }
        pump_messages();
    }
}

/// Uygulama simgesi — PNG gömülü, ilk kullanımda çözülür. Aktif oturumda
/// sağ alt köşeye yeşil nokta eklenir: bir cihaz bağlıyken fiziksel olarak görünür.
fn app_icon(active_session: bool) -> tray_icon::Icon {
    let png_bytes = include_bytes!("../assets/riflo.png");
    let decoder = png::Decoder::new(&png_bytes[..]);
    let mut reader = decoder.read_info().expect("png decode");
    let mut buf = vec![0u8; reader.output_buffer_size()];
    let info = reader.next_frame(&mut buf).expect("png frame");
    let (w, h) = (info.width, info.height);
    // RGBA olmayan çıktıyı RGBA'ya genişlet — asset RGB/RGBA olabilir
    let raw = &buf[..info.buffer_size()];
    let mut rgba = Vec::with_capacity((w * h * 4) as usize);
    match info.color_type {
        png::ColorType::Rgba => rgba.extend_from_slice(raw),
        png::ColorType::Rgb => {
            for px in raw.chunks_exact(3) {
                rgba.extend_from_slice(px);
                rgba.push(0xff);
            }
        }
        other => panic!("unsupported png color type: {other:?}"),
    }
    if active_session {
        let dot_radius = w / 6;
        let cx = w - dot_radius - 2;
        let cy = h - dot_radius - 2;
        for y in 0..h {
            for x in 0..w {
                let dx = x as i64 - cx as i64;
                let dy = y as i64 - cy as i64;
                let r = dot_radius as i64;
                if dx * dx + dy * dy <= r * r {
                    let i = ((y * w + x) * 4) as usize;
                    // beyaz halka + yeşil iç — koyu/açık tray zemininde okunur
                    if dx * dx + dy * dy <= (r - 3) * (r - 3) {
                        rgba[i] = 0x2e;
                        rgba[i + 1] = 0xc9;
                        rgba[i + 2] = 0x5a;
                    } else {
                        rgba[i] = 0xff;
                        rgba[i + 1] = 0xff;
                        rgba[i + 2] = 0xff;
                    }
                    rgba[i + 3] = 0xff;
                }
            }
        }
    }
    tray_icon::Icon::from_rgba(rgba, w, h).expect("tray icon")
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

fn show_pairing_locked() {
    #[cfg(windows)]
    {
        use windows::Win32::UI::WindowsAndMessaging::{MB_ICONWARNING, MB_OK, MessageBoxW};
        use windows::core::w;
        let text: Vec<u16> = "Çok fazla yanlış deneme. Bu kodun süresi dolunca yeniden üretin.\n"
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect();
        unsafe {
            MessageBoxW(
                None,
                windows::core::PCWSTR(text.as_ptr()),
                w!("Riflo — Eşleştirme kilitli"),
                MB_OK | MB_ICONWARNING,
            );
        }
    }
    #[cfg(not(windows))]
    eprintln!("eşleştirme kilitli: çok fazla yanlış deneme");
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
    let text: Vec<u16> =
        format!("\"{peer_label}\" bu bilgisayara uzaktan bağlanmak istiyor.\n\nİzin verilsin mi?")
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

/// UDP connect hilesiyle yerel IPv4 — trafik göndermez, yalnızca yönlendirme
/// tablosundan çıkış arayüzünü öğrenir. QR payload'unun LAN ip alanı için.
fn lan_ipv4() -> Option<String> {
    let socket = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("8.8.8.8:80").ok()?;
    let addr = socket.local_addr().ok()?;
    Some(addr.ip().to_string())
}

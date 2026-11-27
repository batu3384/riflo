#![windows_subsystem = "windows"]

//! Riflo Windows uygulaması.
//! Argümansız: sistem tepsisi host daemon'ı (kontrol edilen taraf).
//! `riflo.exe pair <peer-id> <pin>` — uzak cihazla eşleş.
//! `riflo.exe connect <peer-id>` — uzak cihazı kontrol et (client).

#[cfg(windows)]
mod autostart;
#[cfg(windows)]
mod client;
#[cfg(windows)]
mod host;
#[cfg(windows)]
mod identity;
#[cfg(windows)]
mod qrwindow;
#[cfg(windows)]
mod tray;
mod l10n;

#[cfg(windows)]
fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("connect") => {
            // peer id opsiyonel: verilmezse LAN'da mDNS ile host keşfedilir
            if let Err(err) = client::connect_and_run(args.get(2).map(String::as_str)) {
                fatal(&err);
            }
        }
        Some("pair") => {
            // kullanım: riflo.exe pair <pin> [peer-id] — LAN'da tek host varsa peer id gerekmez
            let (pin, peer) = match (args.get(2), args.get(3)) {
                (Some(pin), peer) => (pin.clone(), peer.cloned()),
                _ => {
                    fatal("kullanım: riflo.exe pair <6 haneli kod> [peer-id]");
                    return;
                }
            };
            match client::pair_and_save(peer.as_deref(), &pin) {
                Ok(()) => fatal("Eşleşme tamamlandı — artık connect ile bağlanabilirsiniz."),
                Err(err) => fatal(&err),
            }
        }
        _ => host::run(),
    }
}

#[cfg(windows)]
fn fatal(message: &str) {
    use windows::Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MB_OK, MessageBoxW};
    use windows::core::HSTRING;
    unsafe {
        let _ = MessageBoxW(
            None,
            &HSTRING::from(message),
            &HSTRING::from("Riflo"),
            MB_OK | MB_ICONERROR,
        );
    }
}

#[cfg(not(windows))]
fn main() {
    eprintln!("riflo-winapp yalnızca Windows'ta çalışır");
    std::process::exit(1);
}

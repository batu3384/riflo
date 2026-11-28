#![windows_subsystem = "windows"]

//! Riflo Windows uygulaması.
//! Argümansız: sistem tepsisi host daemon'ı (kontrol edilen taraf).
//! `riflo.exe pair <peer-id> <pin>` — uzak cihazla eşleş.
//! `riflo.exe connect <peer-id>` — uzak cihazı kontrol et (client).

mod frameslot;
mod shared;
mod webui;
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
mod service;
#[cfg(windows)]
mod shield;
#[cfg(windows)]
mod tray;
mod l10n;
mod settings;

#[cfg(windows)]
fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("service-install") => {
            // --quiet: installer/unattended zincirlerde MessageBox acilmaz — kutu
            // kullanici etkilesimi bekler ve `waituntilterminated` cagrilari sonsuz
            // takilirdi. sessiz modda cikis koduyla raporlanir.
            let quiet = args.iter().any(|a| a == "--quiet");
            match service::service_install() {
                Ok(()) => {
                    if !quiet {
                        fatal("Riflo servisi kuruldu ve başlatıldı.");
                    }
                }
                Err(err) => {
                    if quiet {
                        eprintln!("{err}");
                        std::process::exit(1);
                    }
                    fatal(&err);
                }
            }
        }
        Some("service-remove") => {
            let quiet = args.iter().any(|a| a == "--quiet");
            match service::service_remove() {
                Ok(()) => {
                    if !quiet {
                        fatal("Riflo servisi kaldırıldı.");
                    }
                }
                Err(err) => {
                    if quiet {
                        eprintln!("{err}");
                        std::process::exit(1);
                    }
                    fatal(&err);
                }
            }
        }
        Some("--service-run") => {
            // SCM tarafindan cagrilir — kullaniciya acik komut degil
            if let Err(err) = service::service_run() {
                fatal(&err);
            }
        }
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
        Some("browse") => {
            if let Err(err) = client::browse_command(args.get(2).map(String::as_str), args.get(3).map(String::as_str)) {
                fatal(&err);
            }
        }
        Some("pull") => {
            let Some(remote) = args.get(2) else {
                fatal("kullanım: riflo.exe pull <uzak-dosya-yolu> [peer-id]");
                return;
            };
            if let Err(err) = client::pull_command(remote, args.get(3).map(String::as_str)) {
                fatal(&err);
            }
        }
        Some("push") => {
            let Some(local) = args.get(2) else {
                fatal("kullanım: riflo.exe push <yerel-dosya> [uzak-dizin] [peer-id]");
                return;
            };
            if let Err(err) = client::push_command(local, args.get(3).map(String::as_str), args.get(4).map(String::as_str)) {
                fatal(&err);
            }
        }
        Some("--tray") => host::run(),
        _ => {
            // tek instance — ikinci kez açılırsa mevcut pencere öne gelir
            if !instance_guard::claim_and_focus_existing() {
                return;
            }
            webui::run()
        }
    }
}

#[cfg(windows)]
mod instance_guard {
    use windows::core::HSTRING;
    use windows::Win32::Foundation::{CloseHandle, ERROR_ALREADY_EXISTS, GetLastError, HANDLE};
    use windows::Win32::System::Threading::CreateMutexW;
    use windows::Win32::UI::WindowsAndMessaging::{FindWindowW, SetForegroundWindow, ShowWindow, SW_RESTORE};

    /// Mutex'i tutan guard proses boyunca yaşamalı — leak kasıtlı.
    pub fn claim_and_focus_existing() -> bool {
        unsafe {
            let Ok(handle) = CreateMutexW(None, true, &HSTRING::from("Local\\RifloGuiSingleInstance")) else {
                return true; // mutex yaratılamazsa engelleme — çalışmak öncelik
            };
            if GetLastError() == ERROR_ALREADY_EXISTS {
                let _ = CloseHandle(handle);
                let existing = FindWindowW(None, &HSTRING::from("Riflo"));
                if let Some(hwnd) = existing.ok().filter(|h| h.0 != std::ptr::null_mut()) {
                    let _ = ShowWindow(hwnd, SW_RESTORE);
                    let _ = SetForegroundWindow(hwnd);
                }
                return false;
            }
            std::mem::forget(handle);
            true
        }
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
    // lokal UI geliştirme köprüsü — ürün Windows'a özel
    webui::run();
}

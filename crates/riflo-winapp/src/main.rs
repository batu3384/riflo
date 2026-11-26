#![windows_subsystem = "windows"]

//! Riflo Windows uygulaması — sistem tepsisi host daemon'ı.
//! Faz 1: kontrol edilen taraf (host). Kimlik, endpoint, eşleştirme, oturum kabulü.
//! Faz 2 (sonra): kontrol eden taraf (client UI).
//!
//! cargo-xwin ile macOS'tan çapraz derlenir:
//! `cargo xwin build -p riflo-winapp --target x86_64-pc-windows-msvc --release`

#[cfg(windows)]
mod host;
#[cfg(windows)]
mod autostart;
#[cfg(windows)]
mod tray;

#[cfg(windows)]
fn main() {
    host::run();
}

#[cfg(not(windows))]
fn main() {
    eprintln!("riflo-winapp yalnızca Windows'ta çalışır");
    std::process::exit(1);
}

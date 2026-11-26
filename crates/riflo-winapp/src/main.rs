//! Riflo Windows uygulaması — sistem tepsisi host daemon'ı.
//! Faz 1: kontrol edilen taraf (host). Kimlik, endpoint, eşleştirme, oturum kabulü.
//! Faz 2 (sonra): kontrol eden taraf (client UI).
//!
//! DOĞRULAMA DURUMU: bu crate macOS'ta derlenemez (ring cross-compile engeli).
//! Windows makinede `cargo build` ile doğrulanacak; derleme hataları orada giderilecek.

#[cfg(windows)]
mod host;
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

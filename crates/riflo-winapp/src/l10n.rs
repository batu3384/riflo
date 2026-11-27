//! In-app language: Turkish source strings are the keys; English table maps
//! them. Missing entries fall back to the source. Preference lives in
//! `%APPDATA%\Riflo\language.txt` ("tr" | "en"), default Turkish.

use std::sync::atomic::{AtomicU8, Ordering};

static LANG: AtomicU8 = AtomicU8::new(0); // 0 = tr, 1 = en

pub fn load() {
    let path = config_path();
    if let Ok(value) = std::fs::read_to_string(&path) {
        set(if value.trim() == "en" { 1 } else { 0 });
    }
}

pub fn is_en() -> bool {
    LANG.load(Ordering::Relaxed) == 1
}

pub fn set(value: u8) {
    LANG.store(value, Ordering::Relaxed);
}

pub fn persist(value: u8) {
    set(value);
    let path = config_path();
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let _ = std::fs::write(path, if value == 1 { "en" } else { "tr" });
}

fn config_path() -> std::path::PathBuf {
    let base = std::env::var("APPDATA").unwrap_or_else(|_| ".".into());
    std::path::PathBuf::from(base).join("Riflo").join("language.txt")
}

/// Localized lookup — the source string is the Turkish key.
pub fn s(source: &str) -> String {
    if !is_en() {
        return source.to_string();
    }
    en(source).unwrap_or(source).to_string()
}

/// `{count}` yer tutuculu kalıplar için.
pub fn f(template: &str, count: usize) -> String {
    s(template).replace("{count}", &count.to_string())
}

fn en(key: &str) -> Option<&'static str> {
    Some(match key {
        "Kontrol eden yok" => "No one is controlling",
        "Tüm bağlantıları kes" => "Disconnect all",
        "Eşleştirme kodu göster" => "Show pairing code",
        "Uzaktan erişim" => "Remote access",
        "Her bağlantıda onay iste" => "Ask for approval on every connection",
        "Windows ile başlat" => "Start with Windows",
        "Çıkış" => "Quit",
        "Dil" => "Language",
        "⚠ {count} cihaz bu PC'yi kontrol ediyor" => "⚠ {count} devices controlling this PC",
        _ => return None,
    })
}

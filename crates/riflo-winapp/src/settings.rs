//! Basit key=value ayar deposu — %APPDATA%/Riflo/settings.txt
//! l10n tercihinden bağımsız genel ayarlar (pano sync, lan-only).

use std::sync::Mutex;

static CACHE: Mutex<Option<std::collections::HashMap<String, String>>> = Mutex::new(None);

fn path() -> std::path::PathBuf {
    let base = std::env::var("APPDATA").unwrap_or_else(|_| ".".into());
    std::path::PathBuf::from(base).join("Riflo").join("settings.txt")
}

fn load() -> std::collections::HashMap<String, String> {
    let mut guard = CACHE.lock().unwrap();
    if let Some(map) = &*guard {
        return map.clone();
    }
    let mut map = std::collections::HashMap::new();
    if let Ok(text) = std::fs::read_to_string(path()) {
        for line in text.lines() {
            if let Some((k, v)) = line.split_once('=') {
                map.insert(k.trim().to_string(), v.trim().to_string());
            }
        }
    }
    *guard = Some(map.clone());
    map
}

pub fn get_bool(key: &str, default: bool) -> bool {
    load().get(key).map(|v| v == "1").unwrap_or(default)
}

pub fn set_bool(key: &str, value: bool) {
    let mut map = load();
    map.insert(key.to_string(), if value { "1".into() } else { "0".into() });
    if let Some(dir) = path().parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let text: String = map.iter().map(|(k, v)| format!("{k}={v}\n")).collect();
    let _ = std::fs::write(path(), text);
    if let Ok(mut guard) = CACHE.lock() {
        *guard = Some(map);
    }
}

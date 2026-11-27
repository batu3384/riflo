//! Windows açılışında otomatik başlatma — HKCU Run anahtarı, kullanıcı tercihine bağlı.
//! İlk çalıştırmada varsayılan AÇIK (uzaktan erişim host'u yeniden başlatma sonrası
//! erişilemez olmamalı); kullanıcı tray'den kapattığında tercihi sentinel dosyayla
//! hatırlanır ve bir daha zorla yazılmaz.

#[cfg(windows)]
use windows::Win32::System::Registry::{
    HKEY, HKEY_CURRENT_USER, KEY_READ, KEY_WRITE, REG_SZ, RegDeleteValueW, RegOpenKeyExW,
    RegQueryValueExW, RegSetValueExW,
};

const RUN_KEY: &str = "Riflo";
const RUN_SUBKEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";

#[cfg(windows)]
fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(std::iter::once(0)).collect()
}

#[cfg(windows)]
fn open_key(access: u32) -> Option<HKEY> {
    use windows::Win32::System::Registry::REG_SAM_FLAGS;
    unsafe {
        let mut key = HKEY::default();
        let err = RegOpenKeyExW(
            HKEY_CURRENT_USER,
            windows::core::PCWSTR(wide(RUN_SUBKEY).as_ptr()),
            Some(0),
            REG_SAM_FLAGS(access),
            &mut key as *mut HKEY,
        );
        (err.0 == 0).then_some(key)
    }
}

/// Run anahtarında kayıt var mı — kullanıcı tercihinin gerçek kaynağı.
#[cfg(windows)]
pub fn is_enabled() -> bool {
    let Some(key) = open_key(KEY_READ.0.into()) else { return false };
    let name = wide(RUN_KEY);
    let mut size: u32 = 0;
    unsafe {
        RegQueryValueExW(key, windows::core::PCWSTR(name.as_ptr()), None, None, None, Some(&mut size)).0
            == 0
    }
}

#[cfg(windows)]
fn write_key() {
    let Ok(exe) = std::env::current_exe() else { return };
    let Some(key) = open_key(KEY_WRITE.0.into()) else { return };
    // autostart sessiz tray modunda açılır — pencere kullanıcı isteyince gelir
    let value = wide(&format!("\"{}\" --tray", exe.to_string_lossy()));
    let name = wide(RUN_KEY);
    unsafe {
        let bytes = std::slice::from_raw_parts(value.as_ptr() as *const u8, value.len() * 2);
        let _ = RegSetValueExW(key, windows::core::PCWSTR(name.as_ptr()), Some(0), REG_SZ, Some(bytes));
    }
}

#[cfg(windows)]
fn delete_key() {
    let Some(key) = open_key(KEY_WRITE.0.into()) else { return };
    let name = wide(RUN_KEY);
    unsafe {
        let _ = RegDeleteValueW(key, windows::core::PCWSTR(name.as_ptr()));
    }
}

/// Kullanıcının autostart'ı kapattığını hatırlayan sentinel — %APPDATA%\Riflo altında.
fn sentinel_path() -> Option<std::path::PathBuf> {
    std::env::var("APPDATA")
        .ok()
        .map(|dir| std::path::Path::new(&dir).join("Riflo").join("autostart-disabled"))
}

fn user_disabled() -> bool {
    sentinel_path().map(|p| p.exists()).unwrap_or(false)
}

fn set_user_disabled(disabled: bool) {
    let Some(path) = sentinel_path() else { return };
    if disabled {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let _ = std::fs::write(&path, b"");
    } else {
        let _ = std::fs::remove_file(&path);
    }
}

/// Uygulama açılışında bir kez çağrılır: yalnızca ilk çalıştırmada autostart'ı kurar.
/// Kullanıcı kapatmışsa (sentinel) ya da zaten kayıtlıysa dokunmaz.
pub fn init() {
    #[cfg(windows)]
    if !is_enabled() && !user_disabled() {
        write_key();
    }
}

/// Tray menüsünden tercih değişikliği — kullanıcının kararı kalıcıdır.
pub fn set_enabled(enabled: bool) {
    #[cfg(windows)]
    {
        if enabled {
            write_key();
        } else {
            delete_key();
        }
    }
    set_user_disabled(!enabled);
}

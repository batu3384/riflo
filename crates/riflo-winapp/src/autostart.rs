//! Windows açılışında otomatik başlatma — HKCU Run anahtarı.
//! Uzaktan erişim host'u yeniden başlatmadan sonra da erişilebilir olmalı;
//! aksi halde kullanıcı PC başına geçmeden bağlanamaz.

#[cfg(windows)]
use windows::Win32::System::Registry::{
    HKEY_CURRENT_USER, HKEY, KEY_WRITE, REG_SZ, RegOpenKeyExW, RegSetValueExW,
};

const RUN_KEY: &str = "Riflo";

/// Mevcut exe yolunu Run anahtarına yazar. Kullanıcı bazlı (HKCU) — yönetici
/// hakkı gerektirmez, yalnızca bu kullanıcı oturum açtığında başlar.
/// Not: oturum açılmadan önce erişim için Windows servisi gerekir — ayrı faz.
#[cfg(windows)]
pub fn register() {
    let Ok(exe) = std::env::current_exe() else { return };
    let value: Vec<u16> = exe
        .to_string_lossy()
        .encode_utf16()
        .chain(std::iter::once(0))
        .collect();
    let sub: Vec<u16> = "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
        .encode_utf16()
        .chain(std::iter::once(0))
        .collect();
    let name: Vec<u16> = RUN_KEY.encode_utf16().chain(std::iter::once(0)).collect();
    unsafe {
        let mut key = HKEY::default();
        if RegOpenKeyExW(
            HKEY_CURRENT_USER,
            windows::core::PCWSTR(sub.as_ptr()),
            Some(0),
            KEY_WRITE,
            &mut key,
        )
        .is_ok()
        {
            let bytes = std::slice::from_raw_parts(value.as_ptr() as *const u8, value.len() * 2);
            let _ = RegSetValueExW(key, windows::core::PCWSTR(name.as_ptr()), Some(0), REG_SZ, Some(bytes));
        }
    }
}

#[cfg(not(windows))]
pub fn register() {}

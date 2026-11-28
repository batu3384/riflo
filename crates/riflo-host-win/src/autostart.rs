//! Windows açılışında otomatik başlatma — HKCU Run anahtarı.
//! Legacy winapp autostart semantiğinin Flutter sürümü: değer adı aynı (`Riflo`)
//! kalır, böylece eski uygulamadan geçişte ayrı autostart kaydı oluşmaz. Değer
//! her zaman çalışan Flutter executable'ına işaret eder.

#![cfg(windows)]

use windows::Win32::System::Registry::{
    HKEY, HKEY_CURRENT_USER, KEY_READ, KEY_WRITE, REG_SAM_FLAGS, REG_SZ, RegCloseKey,
    RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW,
};

use crate::{HostError, Result};

const RUN_VALUE: &str = "Riflo";
const RUN_SUBKEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
const ERROR_FILE_NOT_FOUND: u32 = 2;

fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(std::iter::once(0)).collect()
}

fn registry_error(operation: &str, code: u32) -> HostError {
    HostError::Autostart(format!("{operation} failed: win32 {code}"))
}

struct RunKey(HKEY);

impl RunKey {
    fn open(access: u32) -> Result<Self> {
        unsafe {
            let mut key = HKEY::default();
            let err = RegOpenKeyExW(
                HKEY_CURRENT_USER,
                windows::core::PCWSTR(wide(RUN_SUBKEY).as_ptr()),
                Some(0),
                REG_SAM_FLAGS(access),
                &mut key as *mut HKEY,
            );
            if err.0 != 0 {
                return Err(registry_error("RegOpenKeyExW", err.0));
            }
            Ok(Self(key))
        }
    }
}

impl Drop for RunKey {
    fn drop(&mut self) {
        unsafe {
            let _ = RegCloseKey(self.0);
        }
    }
}

fn query_run_value() -> Option<String> {
    let key = RunKey::open(KEY_READ.0).ok()?;
    let name = wide(RUN_VALUE);
    unsafe {
        let mut size: u32 = 0;
        let status = RegQueryValueExW(
            key.0,
            windows::core::PCWSTR(name.as_ptr()),
            None,
            None,
            None,
            Some(&mut size),
        );
        if status.0 != 0 || size < 2 {
            return None;
        }
        let mut buffer = vec![0u16; (size as usize).div_ceil(2)];
        let status = RegQueryValueExW(
            key.0,
            windows::core::PCWSTR(name.as_ptr()),
            None,
            None,
            Some(buffer.as_mut_ptr() as *mut u8),
            Some(&mut size),
        );
        if status.0 != 0 {
            return None;
        }
        let len = buffer
            .iter()
            .position(|unit| *unit == 0)
            .unwrap_or(buffer.len());
        String::from_utf16(&buffer[..len]).ok()
    }
}

fn executable_from_run_value(value: &str) -> &str {
    let trimmed = value.trim();
    if let Some(rest) = trimmed.strip_prefix('"') {
        rest.split('"').next().unwrap_or("")
    } else {
        trimmed.split_whitespace().next().unwrap_or("")
    }
}

/// Flutter executable'ına işaret eden `Riflo` Run değeri var mı.
/// Bilinçli olarak yalnızca varlık kontrolü yapılmaz: legacy winapp'ten kalan
/// aynı isimli kayıt eski/bilinmeyen exe'ye işaret edebilir; bunu enabled göstermek
/// kullanıcıya bozuk bir autostart vaadi verirdi. Toggle ilk açılışta güncel
/// executable ile üzerine yazar.
pub fn is_enabled() -> bool {
    let Some(value) = query_run_value() else {
        return false;
    };
    let Ok(current) = std::env::current_exe() else {
        return false;
    };
    let expected = current.to_string_lossy().replace('/', "\\").to_lowercase();
    let actual = executable_from_run_value(&value)
        .replace('/', "\\")
        .to_lowercase();
    actual == expected
}

/// HKCU Run kaydını mevcut executable'a yazar ya da kaldırır.
/// Komut satırı argümanı bilinçli yok: Flutter runner şu an `--tray` benzeri
/// ayrı bir mod parse etmiyor; close-to-background davranışı normal process'te
/// de çalışır.
pub fn set_enabled(enabled: bool) -> Result<()> {
    let key = RunKey::open(KEY_WRITE.0)?;
    let name = wide(RUN_VALUE);
    unsafe {
        if enabled {
            let exe = std::env::current_exe()
                .map_err(|err| HostError::Autostart(format!("current_exe: {err}")))?;
            let value = wide(&format!("\"{}\"", exe.to_string_lossy()));
            let bytes = std::slice::from_raw_parts(value.as_ptr() as *const u8, value.len() * 2);
            let err = RegSetValueExW(
                key.0,
                windows::core::PCWSTR(name.as_ptr()),
                Some(0),
                REG_SZ,
                Some(bytes),
            );
            if err.0 != 0 {
                return Err(registry_error("RegSetValueExW", err.0));
            }
        } else {
            let err = RegDeleteValueW(key.0, windows::core::PCWSTR(name.as_ptr()));
            if err.0 != 0 && err.0 != ERROR_FILE_NOT_FOUND {
                return Err(registry_error("RegDeleteValueW", err.0));
            }
        }
    }
    Ok(())
}

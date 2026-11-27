use std::sync::Mutex;

#[cfg(not(target_os = "ios"))]
use keyring::Entry;
#[cfg(target_os = "ios")]
use keyring_core::Entry;
use zeroize::Zeroizing;

use crate::{CryptoError, DEVICE_SECRET_KEY_LEN, DeviceIdentity, Result};

pub trait IdentityStore: Send + Sync {
    fn load_or_create(&self) -> Result<DeviceIdentity>;
    fn delete(&self) -> Result<()>;
}

#[derive(Debug, Clone)]
pub struct KeyringIdentityStore {
    service: String,
    account: String,
}

impl KeyringIdentityStore {
    pub fn new(service: impl Into<String>, account: impl Into<String>) -> Result<Self> {
        let service = service.into();
        let account = account.into();
        if service.is_empty() {
            return Err(CryptoError::InvalidConfiguration(
                "service must not be empty",
            ));
        }
        if account.is_empty() {
            return Err(CryptoError::InvalidConfiguration(
                "account must not be empty",
            ));
        }
        Ok(Self { service, account })
    }

    fn entry(&self) -> Result<Entry> {
        Entry::new(&self.service, &self.account)
            .map_err(|err| CryptoError::Keyring(err.to_string()))
    }
}

impl IdentityStore for KeyringIdentityStore {
    fn load_or_create(&self) -> Result<DeviceIdentity> {
        let entry = self.entry()?;
        match entry.get_secret() {
            Ok(secret) => {
                let secret = Zeroizing::new(secret);
                if secret.len() != DEVICE_SECRET_KEY_LEN {
                    return Err(CryptoError::InvalidKeyLength {
                        expected: DEVICE_SECRET_KEY_LEN,
                        actual: secret.len(),
                    });
                }
                let mut seed = Zeroizing::new([0_u8; DEVICE_SECRET_KEY_LEN]);
                seed.copy_from_slice(&secret[..]);
                Ok(DeviceIdentity::from_seed(*seed))
            }
            Err(keyring::Error::NoEntry) => {
                let identity = DeviceIdentity::generate()?;
                entry
                    .set_secret(&identity.seed_bytes()[..])
                    .map_err(|err| CryptoError::Keyring(err.to_string()))?;
                Ok(identity)
            }
            Err(err) => Err(CryptoError::Keyring(err.to_string())),
        }
    }

    fn delete(&self) -> Result<()> {
        match self.entry()?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(err) => Err(CryptoError::Keyring(err.to_string())),
        }
    }
}

#[derive(Debug, Default)]
pub struct MemoryIdentityStore {
    identity: Mutex<Option<DeviceIdentity>>,
}

impl MemoryIdentityStore {
    pub const fn new() -> Self {
        Self {
            identity: Mutex::new(None),
        }
    }
}

impl IdentityStore for MemoryIdentityStore {
    fn load_or_create(&self) -> Result<DeviceIdentity> {
        let mut guard = self
            .identity
            .lock()
            .map_err(|_| CryptoError::StorePoisoned)?;
        if let Some(identity) = guard.as_ref() {
            return Ok(identity.clone());
        }
        let identity = DeviceIdentity::generate()?;
        *guard = Some(identity.clone());
        Ok(identity)
    }

    fn delete(&self) -> Result<()> {
        let mut guard = self
            .identity
            .lock()
            .map_err(|_| CryptoError::StorePoisoned)?;
        *guard = None;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn memory_store_returns_stable_identity_until_deleted() {
        let store = MemoryIdentityStore::new();
        let first = store.load_or_create().expect("load first identity");
        let second = store.load_or_create().expect("load second identity");
        assert_eq!(first.public_key(), second.public_key());
        store.delete().expect("delete identity");
        let third = store.load_or_create().expect("load replacement identity");
        assert_ne!(first.public_key(), third.public_key());
    }

    #[test]
    fn keyring_store_rejects_empty_names() {
        assert!(KeyringIdentityStore::new("", "account").is_err());
        assert!(KeyringIdentityStore::new("service", "").is_err());
    }
}

/// Dosya-tabanlı kimlik deposu — platform keyring'i erişilemezken fallback.
/// SSH/servis oturumlarında Windows Credential Manager ERROR_NO_SUCH_LOGON_SESSION
/// döner; kimlik yine de kalıcı olmalı yoksa her başlatmada cihaz kimliği değişir
/// ve tüm eşleşmeler bozulur. Dosya kullanıcı profilinde durur (ACL profil
/// korumasına dayanır) — keyring kadar güçlü değil, kimliksizlikten iyi.
#[derive(Debug, Clone)]
pub struct FileIdentityStore {
    path: std::path::PathBuf,
}

impl FileIdentityStore {
    pub const fn new(path: std::path::PathBuf) -> Self {
        Self { path }
    }
}

impl IdentityStore for FileIdentityStore {
    fn load_or_create(&self) -> Result<DeviceIdentity> {
        match std::fs::read(&self.path) {
            Ok(secret) => {
                if secret.len() != DEVICE_SECRET_KEY_LEN {
                    return Err(CryptoError::InvalidKeyLength {
                        expected: DEVICE_SECRET_KEY_LEN,
                        actual: secret.len(),
                    });
                }
                let mut seed = Zeroizing::new([0_u8; DEVICE_SECRET_KEY_LEN]);
                seed.copy_from_slice(&secret[..]);
                Ok(DeviceIdentity::from_seed(*seed))
            }
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
                let identity = DeviceIdentity::generate()?;
                if let Some(parent) = self.path.parent() {
                    std::fs::create_dir_all(parent)
                        .map_err(|e| CryptoError::Keyring(e.to_string()))?;
                }
                std::fs::write(&self.path, &identity.seed_bytes()[..])
                    .map_err(|e| CryptoError::Keyring(e.to_string()))?;
                Ok(identity)
            }
            Err(err) => Err(CryptoError::Keyring(err.to_string())),
        }
    }

    fn delete(&self) -> Result<()> {
        match std::fs::remove_file(&self.path) {
            Ok(()) => Ok(()),
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(err) => Err(CryptoError::Keyring(err.to_string())),
        }
    }
}

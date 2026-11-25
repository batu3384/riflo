use std::{collections::HashSet, sync::RwLock};

use crate::{CryptoError, DevicePublicKey, Result};

#[cfg(not(target_os = "ios"))]
use keyring::Entry;
#[cfg(target_os = "ios")]
use keyring_core::Entry;

const TRUSTED_SERVICE: &str = "com.riflo.trusted-peers";

#[derive(Debug, Default)]
pub struct TrustedPeers {
    peers: RwLock<HashSet<DevicePublicKey>>,
    account: Option<String>,
}

impl TrustedPeers {
    pub fn new() -> Self {
        Self {
            peers: RwLock::new(HashSet::new()),
            account: None,
        }
    }

    /// Keychain-backed kalıcı kayıt — SECURITY.md §6: kayıtlar platform korumalı
    /// depoda tutulur. Startup'ta `load` çağrılır; trust/revote otomatik persist eder.
    /// Test ortamlarında RIFLO_IDENTITY_MEMORY=1 persistence'ı devre dışı bırakır.
    pub fn persistent(account: &str) -> Self {
        if std::env::var("RIFLO_IDENTITY_MEMORY").as_deref() == Ok("1") {
            return Self::new();
        }
        Self {
            peers: RwLock::new(HashSet::new()),
            account: Some(account.to_owned()),
        }
    }

    fn entry(&self) -> Option<Result<Entry>> {
        self.account
            .as_ref()
            .map(|account| Entry::new(TRUSTED_SERVICE, account).map_err(|err| CryptoError::Keyring(err.to_string())))
    }

    /// Keychain'deki kayıtları memory'ye yükler — startup'ta bir kez.
    /// Kayıt bütünlüğü bozuksa (parse hatası) o satır atlanır; spec gereği
    /// bütünlüğü bozulan peer zaten bağlanamaz çünkü listeye girmez.
    pub fn load(&self) -> Result<()> {
        let Some(entry) = self.entry() else { return Ok(()) };
        let entry = entry?;
        let Ok(secret) = entry.get_secret() else { return Ok(()) };
        let Ok(text) = String::from_utf8(secret) else { return Ok(()) };
        let mut loaded = HashSet::new();
        for line in text.lines() {
            let line = line.trim();
            if line.len() != 64 {
                continue;
            }
            let Ok(bytes) = hex_decode(line) else { continue };
            let mut raw = [0_u8; 32];
            raw.copy_from_slice(&bytes);
            if let Ok(key) = DevicePublicKey::from_bytes(&raw) {
                loaded.insert(key);
            }
        }
        let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
        *peers = loaded;
        Ok(())
    }

    fn persist(&self) -> Result<()> {
        let Some(entry) = self.entry() else { return Ok(()) };
        let entry = entry?;
        let peers = self.peers.read().map_err(|_| CryptoError::StorePoisoned)?;
        let mut lines: Vec<String> = peers
            .iter()
            .map(|key| hex_encode(key.as_bytes()))
            .collect();
        lines.sort();
        entry
            .set_secret(lines.join("\n").as_bytes())
            .map_err(|err| CryptoError::Keyring(err.to_string()))
    }

    pub fn trust(&self, peer: DevicePublicKey) -> Result<bool> {
        let inserted = {
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            peers.insert(peer)
        };
        if inserted {
            self.persist()?;
        }
        Ok(inserted)
    }

    pub fn revoke(&self, peer: &DevicePublicKey) -> Result<bool> {
        let removed = {
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            peers.remove(peer)
        };
        if removed {
            self.persist()?;
        }
        Ok(removed)
    }

    pub fn contains(&self, peer: &DevicePublicKey) -> bool {
        self.peers
            .read()
            .map(|peers| peers.contains(peer))
            .unwrap_or(false)
    }

    pub fn snapshot(&self) -> Result<Vec<DevicePublicKey>> {
        let peers = self.peers.read().map_err(|_| CryptoError::StorePoisoned)?;
        Ok(peers.iter().copied().collect())
    }
}

fn hex_encode(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn hex_decode(text: &str) -> std::result::Result<Vec<u8>, ()> {
    if text.len() % 2 != 0 {
        return Err(());
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).map_err(|_| ()))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::DeviceIdentity;

    #[test]
    fn trust_revoke_and_fail_closed_lookup() {
        let peers = TrustedPeers::new();
        let identity = DeviceIdentity::generate().expect("generate identity");
        let key = identity.public_key();
        assert!(!peers.contains(&key));
        assert!(peers.trust(key).expect("trust peer"));
        assert!(peers.contains(&key));
        assert!(peers.revoke(&key).expect("revoke peer"));
        assert!(!peers.contains(&key));
    }
}

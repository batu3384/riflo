use std::{collections::HashSet, sync::RwLock};

use crate::{CryptoError, DevicePublicKey, Result};

#[derive(Debug, Default)]
pub struct TrustedPeers {
    peers: RwLock<HashSet<DevicePublicKey>>,
}

impl TrustedPeers {
    pub fn new() -> Self {
        Self {
            peers: RwLock::new(HashSet::new()),
        }
    }

    pub fn trust(&self, peer: DevicePublicKey) -> Result<bool> {
        let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
        Ok(peers.insert(peer))
    }

    pub fn revoke(&self, peer: &DevicePublicKey) -> Result<bool> {
        let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
        Ok(peers.remove(peer))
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

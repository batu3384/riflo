use riflo_crypto::{DevicePublicKey, TrustedPeers};

use crate::PeerId;

pub trait TrustPolicy: Send + Sync {
    fn is_trusted(&self, peer: &PeerId) -> bool;
}

impl<F> TrustPolicy for F
where
    F: Fn(&PeerId) -> bool + Send + Sync,
{
    fn is_trusted(&self, peer: &PeerId) -> bool {
        self(peer)
    }
}

impl TrustPolicy for TrustedPeers {
    fn is_trusted(&self, peer: &PeerId) -> bool {
        match DevicePublicKey::from_bytes(peer.as_bytes()) {
            Ok(public_key) => self.contains(&public_key),
            Err(_) => false,
        }
    }
}

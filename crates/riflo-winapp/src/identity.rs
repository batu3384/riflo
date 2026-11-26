//! Host ve client arasında paylaşılan kimlik/endpoint iskeleti.
//! Kimlik Windows Credential Manager'da tek — cihazın kimliği rolden bağımsız.

#![cfg(windows)]

use std::sync::Arc;

use riflo_crypto::{DeviceIdentity, IdentityStore, KeyringIdentityStore, TrustedPeers};
use riflo_net::{
    EndpointConfig, NetworkMode, PairingState, RifloEndpoint, TrustPolicy,
};

/// Client rolü endpoint'i: internet modu, client güven listesi.
/// Dönen trusted listesi eşleşme kayıtlarının yazıldığı yerdir.
pub async fn client_endpoint() -> Result<(RifloEndpoint, DeviceIdentity, Arc<TrustedPeers>), String> {
    let store = KeyringIdentityStore::new("ai.riflo", "device-identity")
        .map_err(|e| format!("kimlik deposu açılamadı: {e}"))?;
    let identity = store
        .load_or_create()
        .map_err(|e| format!("kimlik yüklenemedi: {e}"))?;
    // client rolü listesi — ffi'deki "riflo-default-trusted" ile aynı ad
    let trusted = Arc::new(TrustedPeers::persistent("riflo-default-trusted"));
    trusted.load().ok();

    let pairing = Arc::new(PairingState::new());
    let policy: Arc<dyn TrustPolicy> = Arc::new({
        let trusted = Arc::clone(&trusted);
        let pairing = Arc::clone(&pairing);
        move |peer: &riflo_net::PeerId| {
            riflo_net::TrustPolicy::is_trusted(trusted.as_ref(), peer) || pairing.is_armed()
        }
    });
    let config = EndpointConfig::new(identity.clone(), NetworkMode::Internet, policy);
    let config = EndpointConfig {
        relay_url: std::env::var("RIFLO_RELAY_URL").ok().filter(|v| !v.is_empty()),
        ..config
    };
    let endpoint = RifloEndpoint::bind(config)
        .await
        .map_err(|e| format!("endpoint açılamadı: {e}"))?;
    Ok((endpoint, identity, trusted))
}

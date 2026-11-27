//! Host ve client arasında paylaşılan kimlik/endpoint iskeleti.
//! Kimlik Windows Credential Manager'da tek — cihazın kimliği rolden bağımsız.

#![cfg(windows)]

use std::sync::Arc;

use riflo_crypto::{DeviceIdentity, IdentityStore, KeyringIdentityStore, TrustedPeers};
use riflo_net::{
    EndpointConfig, NetworkMode, PairingState, RifloEndpoint, TrustPolicy,
};


use riflo_crypto::FileIdentityStore;

/// Kimliği keyring'den yükler; erişilemezse (SSH/servis oturumu — Windows
/// ERROR_NO_SUCH_LOGON_SESSION) kullanıcı profilindeki dosya deposuna düşer.
/// İki depo da kalıcıdır — hangisi kullanılırsa kullanılsın cihaz kimliği
/// yeniden başlatmalarda sabit kalır.
pub fn load_identity() -> Result<DeviceIdentity, String> {
    let keyring = KeyringIdentityStore::new("ai.riflo", "device-identity")
        .map_err(|e| format!("kimlik deposu açılamadı: {e}"))?;
    match keyring.load_or_create() {
        Ok(identity) => Ok(identity),
        Err(keyring_err) => {
            let path = std::env::var_os("APPDATA")
                .map(std::path::PathBuf::from)
                .unwrap_or_else(|| std::path::PathBuf::from("."))
                .join("Riflo")
                .join("identity.key");
            let file_store = FileIdentityStore::new(path);
            file_store.load_or_create().map_err(|file_err| {
                format!("kimlik yüklenemedi (keyring: {keyring_err}; dosya: {file_err})")
            })
        }
    }
}

/// Client rolü endpoint'i: internet modu, client güven listesi.
/// Dönen trusted listesi eşleşme kayıtlarının yazıldığı yerdir.
/// PairingState trust policy'ye bağlıdır — eşleşme öncesi `set_open(true)`
/// çağrılmalı, yoksa connect UntrustedPeer ile reddedilir (ffi kalıbı).
pub async fn client_endpoint() -> Result<(RifloEndpoint, DeviceIdentity, Arc<TrustedPeers>, Arc<PairingState>), String> {
    let identity = load_identity()?;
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
    Ok((endpoint, identity, trusted, pairing))
}

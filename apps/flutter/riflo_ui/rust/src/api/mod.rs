use std::sync::Arc;
use crate::frb_generated::StreamSink;

fn spike_runtime() -> &'static tokio::runtime::Runtime {
    use std::sync::OnceLock;
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| tokio::runtime::Runtime::new().expect("spike runtime"))
}

fn dbglog(msg: &str) {
    use std::io::Write;
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open("/tmp/riflo-flutter-dbg.log") {
        let _ = writeln!(f, "{}", msg);
    }
}

/// Spike dilim 1: crypto katmani — sync, tokio gerektirmez.
pub fn generate_peer_id_hex() -> String {
    let identity = riflo_crypto::DeviceIdentity::generate().expect("identity");
    identity.public_key().to_string()
}

/// Spike dilim 2 (KRITIK): iroh+tokio async zinciri FRB ile calisiyor mu.
pub async fn test_endpoint_bind() -> anyhow::Result<String> {
    let identity = riflo_crypto::DeviceIdentity::generate().expect("identity");
    let policy: Arc<dyn riflo_net::TrustPolicy> = Arc::new(|_peer: &riflo_net::PeerId| true);
    let config = riflo_net::EndpointConfig::new(identity, riflo_net::NetworkMode::LanOnly, policy);
    let endpoint = riflo_net::RifloEndpoint::bind(config).await?;
    Ok(format!("{:?}", endpoint.local_peer()))
}

/// Dart tarafina giden cihaz dto'su — frb struct olarak serilestirilir.
pub struct DeviceDto {
    pub peer_id_hex: String,
    pub name: String,
    pub platform: String,
    pub addrs: Vec<String>,
}

fn peer_debug_hex(peer: &riflo_net::PeerId) -> String {
    format!("{:?}", peer)
        .trim_start_matches("PeerId(")
        .trim_end_matches(')')
        .to_string()
}

/// Spike dilim 3: mdns discovery stream — rust async -> dart stream.
pub fn watch_devices(sink: StreamSink<DeviceDto>) {
    spike_runtime().spawn(async move {
        let browser = match riflo_net::MdnsBrowser::start() {
            Ok(browser) => browser,
            Err(e) => {
                dbglog(&format!("watch_devices: browser start HATA {:?}", e));
                return;
            }
        };
        dbglog("watch_devices: browser basladi");
        loop {
            match browser.next_peer().await {
                Ok(peer) => {
                    let dto = DeviceDto {
                        peer_id_hex: peer_debug_hex(&peer.peer_id),
                        name: peer.device_name.clone().unwrap_or_default(),
                        platform: peer.platform.clone().unwrap_or_default(),
                        addrs: peer.direct_addrs.iter().map(|a| a.to_string()).collect(),
                    };
                    if sink.add(dto).is_err() {
                        dbglog("watch_devices: sink add hatasi");
                        break;
                    }
                }
                Err(e) => {
                    dbglog(&format!("watch_devices: next_peer HATA {:?}", e));
                    break;
                }
            }
        }
    });
}

// --- Faz 2: session state + pair + connect ---

use std::collections::HashMap;
use std::sync::Mutex as StdMutex;

struct SpikeState {
    endpoint: riflo_net::RifloEndpoint,
    identity: riflo_crypto::DeviceIdentity,
    trusted: Arc<riflo_crypto::TrustedPeers>,
    pairing: Arc<riflo_net::PairingState>,
    discovered: StdMutex<HashMap<String, riflo_net::DiscoveredPeer>>,
}

fn spike_state() -> &'static StdMutex<Option<Arc<SpikeState>>> {
    use std::sync::OnceLock;
    static STATE: OnceLock<StdMutex<Option<Arc<SpikeState>>>> = OnceLock::new();
    STATE.get_or_init(|| StdMutex::new(None))
}

/// Endpoint'i kalici kimlikle kurar — tekrar cagirimda mevcut state'i doner.
pub async fn init_spike() -> anyhow::Result<String> {
    if let Some(existing) = spike_state().lock().expect("state").as_ref() {
        return Ok(peer_debug_hex(&existing.endpoint.local_peer()));
    }
    let store = riflo_crypto::FileIdentityStore::new(std::path::PathBuf::from("/tmp/riflo-flutter-identity"));
    let identity = riflo_crypto::IdentityStore::load_or_create(&store)
        .map_err(|e| anyhow::anyhow!("identity: {e}"))?;
    let trusted = Arc::new(riflo_crypto::TrustedPeers::new());
    let pairing = Arc::new(riflo_net::PairingState::new());
    let trusted_policy = Arc::clone(&trusted);
    let pairing_policy = Arc::clone(&pairing);
    let policy: Arc<dyn riflo_net::TrustPolicy> = Arc::new(move |peer: &riflo_net::PeerId| {
        pairing_policy.is_armed()
            || match riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()) {
                Ok(key) => trusted_policy.contains(&key),
                Err(_) => false,
            }
    });
    let config = riflo_net::EndpointConfig::new(
        identity.clone(),
        riflo_net::NetworkMode::Internet,
        policy,
    );
    let endpoint = riflo_net::RifloEndpoint::bind(config).await?;
    let peer_hex = peer_debug_hex(&endpoint.local_peer());
    let state = Arc::new(SpikeState {
        endpoint,
        identity,
        trusted,
        pairing,
        discovered: StdMutex::new(HashMap::new()),
    });
    *spike_state().lock().expect("state") = Some(state);
    dbglog(&format!("init_spike: endpoint kuruldu {peer_hex}"));
    Ok(peer_hex)
}

/// discovery stream'inin state kayitli varyanti — connect icin addr lazim.
pub fn watch_devices_registered(sink: StreamSink<DeviceDto>) {
    spike_runtime().spawn(async move {
        let browser = match riflo_net::MdnsBrowser::start() {
            Ok(browser) => browser,
            Err(e) => {
                dbglog(&format!("watch2: browser HATA {:?}", e));
                return;
            }
        };
        loop {
            match browser.next_peer().await {
                Ok(peer) => {
                    let hex = peer_debug_hex(&peer.peer_id);
                    if let Some(state) = spike_state().lock().expect("state").as_ref() {
                        state.discovered.lock().expect("disc").insert(hex.clone(), peer.clone());
                    }
                    let dto = DeviceDto {
                        peer_id_hex: hex,
                        name: peer.device_name.clone().unwrap_or_default(),
                        platform: peer.platform.clone().unwrap_or_default(),
                        addrs: peer.direct_addrs.iter().map(|a| a.to_string()).collect(),
                    };
                    if sink.add(dto).is_err() {
                        break;
                    }
                }
                Err(_) => break,
            }
        }
    });
}

/// Pairing: kesfedilmis peer'a connect + client_pair + trust kaydi.
pub async fn pair_device(peer_hex: String, pin: String) -> anyhow::Result<String> {
    let state = spike_state().lock().expect("state").clone()
        .ok_or_else(|| anyhow::anyhow!("init_spike once cagirilmali"))?;
    let peer = state.discovered.lock().expect("disc").get(&peer_hex).cloned()
        .ok_or_else(|| anyhow::anyhow!("peer kesfedilmedi: {peer_hex}"))?;
    state.pairing.set_open(true);
    let connection = state.endpoint.connect(&peer).await;
    if connection.is_err() {
        state.pairing.set_open(false);
    }
    let connection = connection.map_err(|e| anyhow::anyhow!("connect: {e}"))?;
    let outcome = riflo_net::client_pair(&connection, &state.identity, &pin, "riflo-flutter").await
        .map_err(|e| anyhow::anyhow!("pair: {e}"))?;
    dbglog(&format!("pair_device: accepted={}", outcome.accepted));
    if outcome.accepted {
        if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(connection.remote_peer().as_bytes()) {
            let _ = state.trusted.trust_with_name(key, &peer.device_name.clone().unwrap_or_default());
        }
        Ok(format!("accepted:{}", outcome.host_name))
    } else {
        Ok("rejected".to_string())
    }
}

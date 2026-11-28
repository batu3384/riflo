use std::sync::Arc;
use crate::frb_generated::StreamSink;

/// Spike dilim 1: crypto katmani — sync, tokio gerektirmez.
pub fn generate_peer_id_hex() -> String {
    let identity = riflo_crypto::DeviceIdentity::generate().expect("identity");
    identity.public_key().to_string()
}

/// Spike dilim 2 (KRITIK): iroh+tokio async zinciri FRB ile calisiyor mu.
/// LanOnly endpoint bind eder, basariliysa peer id doner.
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

/// Spike dilim 3 (KRITIK): surekli event akisi — mdns discovery stream'i.
/// pivotun ikinci teknik sorusu: rust async stream -> dart stream.
fn dbglog(msg: &str) {
    use std::io::Write;
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open("/tmp/riflo-flutter-dbg.log") {
        let _ = writeln!(f, "{}", msg);
    }
}

fn spike_runtime() -> &'static tokio::runtime::Runtime {
    use std::sync::OnceLock;
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| tokio::runtime::Runtime::new().expect("spike runtime"))
}

pub fn watch_devices(sink: StreamSink<DeviceDto>) {
    dbglog("watch_devices: cagirildi");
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
                    dbglog(&format!("watch_devices: peer {:?}", peer.device_name));
                    let dto = DeviceDto {
                        peer_id_hex: format!("{:?}", peer.peer_id),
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

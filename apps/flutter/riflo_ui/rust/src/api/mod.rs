use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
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

#[derive(Clone)]
struct HostEvent {
    kind: &'static str,
    peer_id_hex: String,
    name: String,
}

struct SpikeState {
    endpoint: riflo_net::RifloEndpoint,
    identity: riflo_crypto::DeviceIdentity,
    trusted: Arc<riflo_crypto::TrustedPeers>,
    pairing: Arc<riflo_net::PairingState>,
    discovered: StdMutex<HashMap<String, riflo_net::DiscoveredPeer>>,
    /// mDNS fullname → peer id eslemesi; Lost event'i yalniz fullname tasir.
    service_peers: StdMutex<HashMap<String, String>>,
    device_name: StdMutex<String>,
    host_enabled: AtomicBool,
    advertiser: StdMutex<Option<riflo_net::MdnsAdvertiser>>,
    accept_task: StdMutex<Option<tokio::task::JoinHandle<()>>>,
    host_sessions: StdMutex<Vec<Arc<riflo_net::HostSession>>>,
    host_events: tokio::sync::broadcast::Sender<HostEvent>,
    /// PairingState PIN'i guvenlik geregi geri okutamaz; yalnizca UI'da gostermek
    /// icin arm aninda uretilen kopya burada tutulur. Kullanilinca/disarm'da silinir.
    pairing_pin: StdMutex<Option<String>>,
}

/// Dart tarafina giden kesif event'i — found/lost ayrimi offline state icin sart.
pub struct DeviceEventDto {
    pub kind: String,
    pub peer_id_hex: String,
    pub name: String,
    pub platform: String,
    pub addrs: Vec<String>,
    pub mac_hex: String,
}

/// Kalici trust kaydi — Settings ve "Bu Mac" listeleri bununla birleşir.
pub struct TrustedPeerDto {
    pub peer_id_hex: String,
    pub name: String,
    pub paired_at_unix: i64,
    pub last_used_unix: i64,
    pub revoked: bool,
}

/// Yerel cihaz/host durumu — ThisDevice ekraninin tek veri kaynagi.
pub struct LocalDeviceDto {
    pub peer_id_hex: String,
    pub device_name: String,
    pub platform: String,
    pub sharing_enabled: bool,
    pub active_sessions: u32,
    pub pairing_status: String,
    /// Gecerli PIN yoksa bos string (FRB Option karsiligini basit tutar).
    pub pairing_pin: String,
}

/// Ici host accept loop'undan gelen asenkron degisimler.
pub struct HostEventDto {
    pub kind: String,
    pub peer_id_hex: String,
    pub name: String,
}

fn spike_state() -> &'static StdMutex<Option<Arc<SpikeState>>> {
    use std::sync::OnceLock;
    static STATE: OnceLock<StdMutex<Option<Arc<SpikeState>>>> = OnceLock::new();
    STATE.get_or_init(|| StdMutex::new(None))
}

fn app_data_dir() -> PathBuf {
    if let Some(custom) = std::env::var_os("RIFLO_FLUTTER_DATA_DIR") {
        return PathBuf::from(custom);
    }
    #[cfg(target_os = "macos")]
    if let Some(home) = std::env::var_os("HOME") {
        return PathBuf::from(home)
            .join("Library")
            .join("Application Support")
            .join("riflo-flutter");
    }
    #[cfg(target_os = "windows")]
    if let Some(appdata) = std::env::var_os("APPDATA") {
        return PathBuf::from(appdata).join("RifloFlutter");
    }
    #[cfg(all(not(target_os = "macos"), not(target_os = "windows")))]
    if let Some(xdg) = std::env::var_os("XDG_DATA_HOME") {
        return PathBuf::from(xdg).join("riflo-flutter");
    }
    #[cfg(all(not(target_os = "macos"), not(target_os = "windows")))]
    if let Some(home) = std::env::var_os("HOME") {
        return PathBuf::from(home).join(".local").join("share").join("riflo-flutter");
    }
    std::env::temp_dir().join("riflo-flutter")
}

fn identity_path() -> PathBuf {
    std::env::var_os("RIFLO_FLUTTER_IDENTITY_FILE")
        .or_else(|| std::env::var_os("RIFLO_IDENTITY_FILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| app_data_dir().join("identity.key"))
}

fn trust_path() -> PathBuf {
    std::env::var_os("RIFLO_FLUTTER_TRUST_FILE")
        .or_else(|| std::env::var_os("RIFLO_TRUST_FILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| app_data_dir().join("trusted.store"))
}

fn sanitized_device_name(name: &str) -> String {
    let trimmed = name.trim();
    let fallback = if trimmed.is_empty() { "Riflo device" } else { trimmed };
    let mut end = fallback.len().min(riflo_protocol::MAX_DEVICE_NAME_LEN);
    while !fallback.is_char_boundary(end) {
        end -= 1;
    }
    fallback[..end].to_owned()
}

async fn ensure_spike_state(device_name: Option<String>) -> anyhow::Result<Arc<SpikeState>> {
    if let Some(existing) = spike_state().lock().expect("state").as_ref() {
        if let Some(name) = device_name {
            *existing.device_name.lock().expect("device-name") = sanitized_device_name(&name);
        }
        return Ok(Arc::clone(existing));
    }

    let store = riflo_crypto::FileIdentityStore::new(identity_path());
    let identity = riflo_crypto::IdentityStore::load_or_create(&store)
        .map_err(|e| anyhow::anyhow!("identity: {e}"))?;
    let trusted = Arc::new(riflo_crypto::TrustedPeers::persistent_file(trust_path()));
    trusted.load().map_err(|e| anyhow::anyhow!("trust load: {e}"))?;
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
    let (host_events, _) = tokio::sync::broadcast::channel(64);
    let state = Arc::new(SpikeState {
        endpoint,
        identity,
        trusted,
        pairing,
        discovered: StdMutex::new(HashMap::new()),
        service_peers: StdMutex::new(HashMap::new()),
        device_name: StdMutex::new(sanitized_device_name(
            device_name.as_deref().unwrap_or("riflo-flutter"),
        )),
        host_enabled: AtomicBool::new(false),
        advertiser: StdMutex::new(None),
        accept_task: StdMutex::new(None),
        host_sessions: StdMutex::new(Vec::new()),
        host_events,
        pairing_pin: StdMutex::new(None),
    });
    *spike_state().lock().expect("state") = Some(Arc::clone(&state));
    dbglog(&format!("init_spike: endpoint kuruldu {peer_hex}"));
    Ok(state)
}

/// Endpoint'i kalici kimlikle kurar — tekrar cagirimda mevcut state'i doner.
pub async fn init_spike() -> anyhow::Result<String> {
    let state = ensure_spike_state(None).await?;
    Ok(peer_debug_hex(&state.endpoint.local_peer()))
}

/// Production shell baslatma: OS cihaz adini pairing ilaninda kullanir.
pub async fn init_device(device_name: String) -> anyhow::Result<LocalDeviceDto> {
    ensure_spike_state(Some(device_name)).await?;
    local_device_info()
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

/// Production discovery stream'i — found ve lost event'lerini ayrık iletir.
/// Legacy `watch_devices_registered` spike harness'i icin korunur; shell bunu kullanir.
pub fn watch_device_events(sink: StreamSink<DeviceEventDto>) {
    spike_runtime().spawn(async move {
        let browser = match riflo_net::MdnsBrowser::start() {
            Ok(browser) => browser,
            Err(e) => {
                dbglog(&format!("watch-events: browser HATA {:?}", e));
                return;
            }
        };
        loop {
            let event = match browser.next_event().await {
                Ok(event) => event,
                Err(e) => {
                    dbglog(&format!("watch-events: next_event HATA {:?}", e));
                    break;
                }
            };
            let dto = match event {
                riflo_net::BrowseEvent::Found(peer) => {
                    let hex = peer_debug_hex(&peer.peer_id);
                    if let Some(state) = spike_state().lock().expect("state").as_ref() {
                        state.discovered.lock().expect("disc").insert(hex.clone(), peer.clone());
                        if let Some(service) = &peer.service_name {
                            state.service_peers.lock().expect("service-peers")
                                .insert(service.clone(), hex.clone());
                        }
                    }
                    DeviceEventDto {
                        kind: "found".to_string(),
                        peer_id_hex: hex,
                        name: peer.device_name.clone().unwrap_or_default(),
                        platform: peer.platform.clone().unwrap_or_default(),
                        addrs: peer.direct_addrs.iter().map(|a| a.to_string()).collect(),
                        mac_hex: peer.mac.map(|mac| mac.iter().map(|b| format!("{b:02x}")).collect()).unwrap_or_default(),
                    }
                }
                riflo_net::BrowseEvent::Lost(fullname) => {
                    let peer_hex = spike_state().lock().expect("state").as_ref().and_then(|state| {
                        let hex = state.service_peers.lock().expect("service-peers").remove(&fullname);
                        if let Some(hex) = &hex {
                            state.discovered.lock().expect("disc").remove(hex);
                        }
                        hex
                    });
                    let Some(peer_hex) = peer_hex else { continue };
                    DeviceEventDto {
                        kind: "lost".to_string(),
                        peer_id_hex: peer_hex,
                        name: String::new(),
                        platform: String::new(),
                        addrs: Vec::new(),
                        mac_hex: String::new(),
                    }
                }
            };
            if sink.add(dto).is_err() {
                break;
            }
        }
    });
}

async fn pair_peer(state: Arc<SpikeState>, peer: riflo_net::DiscoveredPeer, pin: String) -> anyhow::Result<String> {
    state.pairing.set_open(true);
    let connection = state.endpoint.connect(&peer).await;
    if connection.is_err() {
        state.pairing.set_open(false);
    }
    let connection = connection.map_err(|e| anyhow::anyhow!("connect: {e}"))?;
    let client_name = state.device_name.lock().expect("device-name").clone();
    let outcome = riflo_net::client_pair(&connection, &state.identity, &pin, &client_name).await;
    state.pairing.set_open(false);
    let outcome = outcome.map_err(|e| anyhow::anyhow!("pair: {e}"))?;
    dbglog(&format!("pair_device: accepted={}", outcome.accepted));
    if outcome.accepted {
        if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(connection.remote_peer().as_bytes()) {
            let fallback = peer.device_name.clone().unwrap_or_default();
            let name = if outcome.host_name.is_empty() { fallback } else { outcome.host_name.clone() };
            let _ = state.trusted.trust_with_name(key, &name);
        }
        Ok(format!("accepted:{}", outcome.host_name))
    } else {
        Ok("rejected".to_string())
    }
}

/// Pairing: kesfedilmis peer'a connect + client_pair + trust kaydi.
pub async fn pair_device(peer_hex: String, pin: String) -> anyhow::Result<String> {
    let state = spike_state().lock().expect("state").clone()
        .ok_or_else(|| anyhow::anyhow!("init_spike once cagirilmali"))?;
    let peer = state.discovered.lock().expect("disc").get(&peer_hex).cloned()
        .ok_or_else(|| anyhow::anyhow!("peer kesfedilmedi: {peer_hex}"))?;
    pair_peer(state, peer, pin).await
}

/// Internet yoluyla pairing — direct adres yok; iroh discovery/relay peer id'den cozer.
pub async fn pair_remote_device(peer_hex: String, pin: String) -> anyhow::Result<String> {
    let state = spike_state().lock().expect("state").clone()
        .ok_or_else(|| anyhow::anyhow!("init_spike once cagirilmali"))?;
    let peer_id: riflo_net::PeerId = peer_hex.trim().parse()
        .map_err(|e| anyhow::anyhow!("gecersiz peer id: {e}"))?;
    let peer = state.discovered.lock().expect("disc").get(&peer_hex).cloned()
        .unwrap_or_else(|| riflo_net::DiscoveredPeer::remote(peer_id));
    pair_peer(state, peer, pin).await
}

// --- Faz 2b: connect + video frame stream ---

pub struct FrameDto {
    pub data: Vec<u8>,
    pub keyframe: bool,
    pub seq: u32,
}

static FRAME_COUNT: AtomicU32 = AtomicU32::new(0);

/// Bagli oturumdan bugune kadar alinan video frame sayisi.
pub fn video_frame_count() -> u32 {
    FRAME_COUNT.load(Ordering::Relaxed)
}

/// Trusted peer'a baglanir, video frame'lerini sink'e aktarir.
/// Her frame ham HEVC bitstream (annexb) — decode dart tarafinda degil
/// ileride native texture ile yapilacak; bu spike'ta akis kaniti.
pub async fn connect_device(peer_hex: String, sink: StreamSink<FrameDto>) -> anyhow::Result<String> {
    let state = spike_state().lock().expect("state").clone()
        .ok_or_else(|| anyhow::anyhow!("init_spike once cagirilmali"))?;
    let peer = state.discovered.lock().expect("disc").get(&peer_hex).cloned()
        .or_else(|| peer_hex.trim().parse::<riflo_net::PeerId>().ok().map(riflo_net::DiscoveredPeer::remote))
        .ok_or_else(|| anyhow::anyhow!("peer kesfedilmedi ve kimlik gecersiz"))?;
    let connection = state.endpoint.connect(&peer).await
        .map_err(|e| anyhow::anyhow!("connect: {e}"))?;
    dbglog("connect_device: baglanti kuruldu");

    let (video_tx, video_rx) = tokio::sync::mpsc::channel(64);
    let (audio_tx, audio_rx) = tokio::sync::mpsc::channel(64);
    let dispatcher = Arc::new(riflo_net::DatagramDispatcher::start(
        connection.clone(),
        video_tx,
        audio_tx,
    ));
    // SLICE-B: rtt olcumu icin dispatcher kopyasi slot'a alinir
    *dispatcher_slot().lock().expect("disp") = Some(Arc::clone(&dispatcher));

    let frame_cb: riflo_net::FrameCallback = Box::new(move |meta, bytes| {
        FRAME_COUNT.fetch_add(1, Ordering::Relaxed);
        let _ = sink.add(FrameDto {
            data: bytes.to_vec(),
            keyframe: meta.keyframe,
            seq: meta.frame_seq,
        });
    });

    // SLICE-B: monitor listesi + pano host->client event bus'a baglanir.
    // cursor callback video slice'inin konusu — dokunulmadi.
    let clipboard_cb: riflo_net::ClipboardCallback = Box::new(move |message| {
        match message {
            riflo_protocol::ClipboardMessage::Text(text) => {
                emit_session_event(SessionEventDto::clipboard_text(text));
            }
            riflo_protocol::ClipboardMessage::ImagePng(png) => {
                emit_session_event(SessionEventDto::clipboard_png(png));
            }
        }
    });
    let monitor_cb: riflo_net::MonitorListCallback = Box::new(move |monitors| {
        emit_session_event(SessionEventDto::monitors(monitors));
    });

    let session = riflo_net::ClientSession::new(
        connection,
        dispatcher,
        riflo_net::ClientMediaPipeline {
            video_rx,
            audio_rx,
            frame_callback: frame_cb,
            cursor_callback: Box::new(|_| {}),
            clipboard_callback: clipboard_cb,
            audio_pcm_callback: Box::new(|_| {}),
            monitor_list_callback: monitor_cb,
        },
        riflo_core::ReassemblerConfig::default(),
    )
    .await
    .map_err(|e| anyhow::anyhow!("session: {e}"))?;
    dbglog("connect_device: session kuruldu");
    if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(session.connection().remote_peer().as_bytes()) {
        let _ = state.trusted.touch(&key);
    }
    let session = Arc::new(session);
    // SLICE-B: chat host->client; input sirali kanal drain'i bu oturuma baglanir
    session.set_chat_callback(Box::new(move |text| {
        emit_session_event(SessionEventDto::chat(text));
    }));
    {
        let (input_tx, input_rx) = tokio::sync::mpsc::unbounded_channel();
        *input_tx_slot().lock().expect("input-tx") = Some(input_tx);
        spawn_input_drain(Arc::clone(&session), input_rx);
    }
    *session_slot().lock().expect("l") = Some(session);
    Ok("session-ok".to_string())
}

/// Aktif client oturumunu kapatir — session sayfasindan cikis ve unutma akisi.
pub async fn disconnect_device() -> anyhow::Result<()> {
    if let Some(session) = session_slot().lock().expect("l").take() {
        session.shutdown();
    }
    // SLICE-B: input kanali ve dispatcher slot'u da temizlenir — kapanan oturuma
    // input gitmemeli; yeni connect'te yenileri kurulur
    *input_tx_slot().lock().expect("input-tx") = None;
    *dispatcher_slot().lock().expect("disp") = None;
    Ok(())
}

/// Host'tan acil keyframe ister — CONTROL_REQUEST_KEYFRAME control mesaji.
/// Decoder sikismasi (backpressure) ya da decode hatasi sonrasi recovery icin:
/// dart tarafi recovery moduna girip ilk keyframe'e kadar frame dusururken
/// bu cagri host'un keyframe'i hemen uretmesini saglar — periyodik keyframe
/// interval'i 2sn'ye cikabildiginden recovery latency'sini bu istek belirler.
pub async fn request_keyframe() -> anyhow::Result<()> {
    let session = session_slot().lock().expect("l").clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))?;
    session.request_keyframe().await
        .map_err(|e| anyhow::anyhow!("request_keyframe: {e}"))
}

fn session_slot() -> &'static StdMutex<Option<Arc<riflo_net::ClientSession>>> {
    use std::sync::OnceLock;
    static SESSION: OnceLock<StdMutex<Option<Arc<riflo_net::ClientSession>>>> = OnceLock::new();
    SESSION.get_or_init(|| StdMutex::new(None))
}

/// Aktif oturuma input gonder — koordinatlar host video piksel uzayinda.
/// action: 0=press, 1=release, 2=move (mouse button icin press/release)
pub async fn send_mouse_input(x: i32, y: i32, kind: String) -> anyhow::Result<()> {
    let session = session_slot().lock().expect("l").clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))?;
    use riflo_protocol::{InputMessage, KeyAction, MouseButton, MouseMoveMode};
    let messages: Vec<InputMessage> = match kind.as_str() {
        "move" => vec![InputMessage::MouseMove { mode: MouseMoveMode::Absolute, x, y }],
        "left_down" => vec![
            InputMessage::MouseMove { mode: MouseMoveMode::Absolute, x, y },
            InputMessage::MouseButton { button: MouseButton::Left, action: KeyAction::Down },
        ],
        "left_up" => vec![
            InputMessage::MouseMove { mode: MouseMoveMode::Absolute, x, y },
            InputMessage::MouseButton { button: MouseButton::Left, action: KeyAction::Up },
        ],
        "right_down" => vec![
            InputMessage::MouseMove { mode: MouseMoveMode::Absolute, x, y },
            InputMessage::MouseButton { button: MouseButton::Right, action: KeyAction::Down },
        ],
        "right_up" => vec![
            InputMessage::MouseMove { mode: MouseMoveMode::Absolute, x, y },
            InputMessage::MouseButton { button: MouseButton::Right, action: KeyAction::Up },
        ],
        _ => return Err(anyhow::anyhow!("bilinmeyen input kind: {kind}")),
    };
    for message in messages {
        session.send_input(message).await.map_err(|e| anyhow::anyhow!("send_input: {e}"))?;
    }
    Ok(())
}

pub async fn send_scroll_input(dx: i32, dy: i32) -> anyhow::Result<()> {
    let session = session_slot().lock().expect("l").clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))?;
    session
        .send_input(riflo_protocol::InputMessage::Scroll { dx: dx as i16, dy: dy as i16 })
        .await
        .map_err(|e| anyhow::anyhow!("send_input: {e}"))
}

// ============================================================================
// FAZ 3 SLICE B — input/chat/monitor/clipboard (SA-flutter-input-chat)
// Bu blok slice B'ye aittir. Video stream kurulumu (connect_device'in frame
// callback'i ve MethodChannel zinciri) başka slice'in konusu — çakışmamak için
// connect_device içindeki slice-B eklemeleri `SLICE-B` işaretiyle ayrılmıştır.
// ============================================================================

/// Dart'dan gelen tek input olayı. `kind` alanina gore diger alanlar yorumlanir:
/// - "move":   x/y normalize 0..=65535 (video icerik rect'i icinde, letterbox-aware —
///             normalizasyon dart tarafinda yapilir; rust yalnizca iletir)
/// - "button": button 0=sol 1=sag 2=orta 3=X1 4=X2 (protokol sirasi), down basili mi
/// - "scroll": x=dx y=dy — protokol birimi satirin 1/10'u
/// - "key":    usage_id HID kullanimi ya da UNICODE_KEY_FLAG|codepoint, down basili mi
///
/// Tek duz struct secimi bilincli: olaylar sirasiyla TEK kanaldan akar; ayri
/// cagri/struct tipleri olsaydi turler arasi siralama kaybolurdu (tik once mi
/// hareket once mi — apple client'in inputQueue ile cozdugu bug sinifi).
pub struct InputEventDto {
    pub kind: String,
    pub x: i32,
    pub y: i32,
    pub button: u32,
    pub down: bool,
    pub usage_id: u32,
}

impl InputEventDto {
    fn to_wire(&self) -> Option<riflo_protocol::InputMessage> {
        use riflo_protocol::{InputMessage, KeyAction, MouseButton, MouseMoveMode};
        let action = if self.down { KeyAction::Down } else { KeyAction::Up };
        match self.kind.as_str() {
            "move" => Some(InputMessage::MouseMove {
                mode: MouseMoveMode::Absolute,
                x: self.x,
                y: self.y,
            }),
            "button" => {
                let button = match self.button {
                    0 => MouseButton::Left,
                    1 => MouseButton::Right,
                    2 => MouseButton::Middle,
                    3 => MouseButton::X1,
                    4 => MouseButton::X2,
                    _ => return None,
                };
                Some(InputMessage::MouseButton { button, action })
            }
            "scroll" => Some(InputMessage::Scroll {
                dx: self.x.clamp(i32::from(i16::MIN), i32::from(i16::MAX)) as i16,
                dy: self.y.clamp(i32::from(i16::MIN), i32::from(i16::MAX)) as i16,
            }),
            "key" => Some(InputMessage::Key {
                usage_id: self.usage_id,
                action,
            }),
            _ => None,
        }
    }
}

/// Sirali input kanalinin gonderici ucu — connect_device her oturumda yeniler.
/// Kanal FIFO: dart tarafi zincirleme (chained) gonderimle cagri sirasini korur,
/// kanal icinde de batch sirasi korunur — uctan uca input ordering garantisi.
fn input_tx_slot() -> &'static StdMutex<Option<tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>>> {
    use std::sync::OnceLock;
    static TX: OnceLock<StdMutex<Option<tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>>>> = OnceLock::new();
    TX.get_or_init(|| StdMutex::new(None))
}

/// Input olaylarini sirali kanala basar — aninda doner, ag backpressure'u
/// dart'i bloklamaz. Webui'nin 200ms batching bug'inin karsiti: hic bekleme yok;
/// tek hareket birlestirme drain tarafinda ve YALNIZCA backpressure birikmis
/// hareketler arasinda yapilir (bayat hareket atmak gecikmeyi AZALTIR).
pub fn send_input_events(events: Vec<InputEventDto>) {
    let tx = input_tx_slot().lock().expect("input-tx").clone();
    let Some(tx) = tx else { return };
    for event in events {
        if let Some(message) = event.to_wire() {
            // receiver dustuyse (oturum kapandi) sessizce dus — input hatasi
            // kullaniciya yuzeylenmez, oturum zaten kopmustur
            let _ = tx.send(message);
        }
    }
}

/// Tek oturumun input drain task'i. Mutlak hareket compaction'i:
/// kanalda bekleyen yeni bir mutlak hareket varsa eskisi gonderilmez —
/// apple client MoveMailbox parity'si. Hareket disindaki olaylar sirayla
/// korunur; hicbir tik/tus/kaydirma compaction'a kurban gitmez.
fn spawn_input_drain(
    session: Arc<riflo_net::ClientSession>,
    mut rx: tokio::sync::mpsc::UnboundedReceiver<riflo_protocol::InputMessage>,
) {
    use riflo_protocol::{InputMessage, MouseMoveMode};
    spike_runtime().spawn(async move {
        'outer: while let Some(mut msg) = rx.recv().await {
            loop {
                let is_move = matches!(msg, InputMessage::MouseMove { mode: MouseMoveMode::Absolute, .. });
                if is_move {
                    match rx.try_recv() {
                        Ok(next @ InputMessage::MouseMove { mode: MouseMoveMode::Absolute, .. }) => {
                            // daha guncel hareket var — bayat olani dus
                            msg = next;
                            continue;
                        }
                        Ok(next) => {
                            if session.send_input(msg).await.is_err() { break 'outer; }
                            msg = next;
                            continue;
                        }
                        Err(_) => {
                            if session.send_input(msg).await.is_err() { break 'outer; }
                            break;
                        }
                    }
                } else {
                    if session.send_input(msg).await.is_err() { break 'outer; }
                    break;
                }
            }
        }
    });
}

// --- session event broadcast: host -> dart (monitor listesi, chat, pano) ---

#[derive(Clone)]
pub struct MonitorDto {
    pub monitor_id: u32,
    pub width: u32,
    pub height: u32,
    pub refresh_mhz: u32,
    pub scale_x100: u32,
    pub position_x: i32,
    pub position_y: i32,
    pub primary: bool,
}

impl From<riflo_protocol::MonitorInfo> for MonitorDto {
    fn from(info: riflo_protocol::MonitorInfo) -> Self {
        Self {
            monitor_id: u32::from(info.monitor_id),
            width: info.width,
            height: info.height,
            refresh_mhz: info.refresh_mhz,
            scale_x100: u32::from(info.scale_x100),
            position_x: info.position_x,
            position_y: info.position_y,
            primary: info.primary,
        }
    }
}

/// Host'tan client'a gelen session ici olaylar. `kind`:
/// - "monitors": monitor listesi (host birden cok kez gonderebilir — dart tarafi
///   kullanici secimini ezmemekle sorumlu, burasi ham iletir)
/// - "chat": text alaninda sohbet mesaji
/// - "clipboard_text": text alaninda uzak pano metni
/// - "clipboard_png": png alaninda uzak pano goruntusu (v1 dart tarafi metne oncelik verir)
#[derive(Clone)]
pub struct SessionEventDto {
    pub kind: String,
    pub text: String,
    pub monitors: Vec<MonitorDto>,
    pub png: Vec<u8>,
}

impl SessionEventDto {
    fn monitors(list: Vec<riflo_protocol::MonitorInfo>) -> Self {
        Self {
            kind: "monitors".to_string(),
            text: String::new(),
            monitors: list.into_iter().map(MonitorDto::from).collect(),
            png: Vec::new(),
        }
    }
    fn chat(text: String) -> Self {
        Self { kind: "chat".to_string(), text, monitors: Vec::new(), png: Vec::new() }
    }
    fn clipboard_text(text: String) -> Self {
        Self { kind: "clipboard_text".to_string(), text, monitors: Vec::new(), png: Vec::new() }
    }
    fn clipboard_png(png: Vec<u8>) -> Self {
        Self { kind: "clipboard_png".to_string(), text: String::new(), monitors: Vec::new(), png }
    }
}

fn session_event_bus() -> &'static tokio::sync::broadcast::Sender<SessionEventDto> {
    use std::sync::OnceLock;
    static BUS: OnceLock<tokio::sync::broadcast::Sender<SessionEventDto>> = OnceLock::new();
    BUS.get_or_init(|| tokio::sync::broadcast::channel(64).0)
}

fn emit_session_event(event: SessionEventDto) {
    // alici yoksa hata doner — oturum sayfasi acilmadan gelen eventler dusebilir;
    // monitor listesi host tarafindan tekrarlandigi icin kayip tolere edilebilir
    let _ = session_event_bus().send(event);
}

/// Session ici event stream'i — dart tarafi oturum sayfasi acilirken subscribe olur.
/// Broadcast: baglanmadan once emit edilenler duser (monitor listesi host'ta
/// tekrarli gonderildigi icin pratik kayip yok).
pub fn watch_session_events(sink: StreamSink<SessionEventDto>) {
    let mut rx = session_event_bus().subscribe();
    spike_runtime().spawn(async move {
        loop {
            match rx.recv().await {
                Ok(event) => {
                    if sink.add(event).is_err() {
                        break;
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    });
}

// --- dispatcher slot: rtt olcumu icin ---

fn dispatcher_slot() -> &'static StdMutex<Option<Arc<riflo_net::DatagramDispatcher>>> {
    use std::sync::OnceLock;
    static SLOT: OnceLock<StdMutex<Option<Arc<riflo_net::DatagramDispatcher>>>> = OnceLock::new();
    SLOT.get_or_init(|| StdMutex::new(None))
}

/// Ag gecikmesi (RTT) milisaniye — olculemezse/session yoksa -1.
/// Dispatcher ping altyapisini paylasir (telemetry reporter zaten 150ms'de bir
/// ping atar); saniyede bir ekstra olcum cagrisi ihmal edilebilir yuk.
pub async fn session_measure_rtt_ms() -> f64 {
    let dispatcher = dispatcher_slot().lock().expect("disp").clone();
    let Some(dispatcher) = dispatcher else { return -1.0 };
    match dispatcher.measure_rtt(std::time::Duration::from_millis(800)).await {
        Ok(rtt) => rtt.as_secs_f64() * 1000.0,
        Err(_) => -1.0,
    }
}

// --- control-plane API'leri: monitor secimi, kalite, chat, pano ---

fn require_session() -> anyhow::Result<Arc<riflo_net::ClientSession>> {
    session_slot().lock().expect("l").clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))
}

/// Monitor secimi — monitor_id protokol u8'i; 255 span ("Tumu") YALNIZ macOS
/// hostlarda anlamli (Windows host span desteklemez — dart tarafi gizler).
pub async fn session_select_monitor(monitor_id: u32) -> anyhow::Result<()> {
    let session = require_session()?;
    let id = u8::try_from(monitor_id).map_err(|_| anyhow::anyhow!("monitor id aralik disi: {monitor_id}"))?;
    session.select_monitor(id).await
        .map_err(|e| anyhow::anyhow!("select_monitor: {e}"))
}

/// Kalite profili: 0=Fluent(Akici) 1=Balanced(Dengeli) 2=Sharp(Keskin).
pub async fn session_set_quality(profile: u32) -> anyhow::Result<()> {
    let session = require_session()?;
    let quality = match profile {
        0 => riflo_protocol::Quality::Fluent,
        1 => riflo_protocol::Quality::Balanced,
        2 => riflo_protocol::Quality::Sharp,
        other => return Err(anyhow::anyhow!("bilinmeyen kalite profili: {other}")),
    };
    session.send_quality_profile(quality).await
        .map_err(|e| anyhow::anyhow!("quality: {e}"))
}

/// Sohbet gonder — hata donerse dart tarafi mesaji failed olarak isaretler
/// (apple client'in try? ile yuttugu hata sinifi; slice B yuzeyler).
pub async fn session_send_chat(text: String) -> anyhow::Result<()> {
    let session = require_session()?;
    session.send_chat(text).await
        .map_err(|e| anyhow::anyhow!("chat: {e}"))
}

/// Metin panosu client -> host. Imaj (PNG) v1 kapsam disi — protokol hazir.
pub async fn session_send_clipboard_text(text: String) -> anyhow::Result<()> {
    let session = require_session()?;
    session.send_clipboard(&riflo_protocol::ClipboardMessage::Text(text)).await
        .map_err(|e| anyhow::anyhow!("clipboard: {e}"))
}

// --- Faz 2 slice 2: production shell state, trust ve inbound pairing host'u ---

fn require_state() -> anyhow::Result<Arc<SpikeState>> {
    spike_state().lock().expect("state").clone()
        .ok_or_else(|| anyhow::anyhow!("init_device/init_spike once cagirilmali"))
}

fn pin_status_text(status: riflo_net::PairingPinStatus) -> &'static str {
    match status {
        riflo_net::PairingPinStatus::Disarmed => "disarmed",
        riflo_net::PairingPinStatus::Valid => "valid",
        riflo_net::PairingPinStatus::Expired => "expired",
        riflo_net::PairingPinStatus::UsedUp => "used",
        riflo_net::PairingPinStatus::Exhausted => "exhausted",
    }
}

fn active_host_session_count(state: &SpikeState) -> u32 {
    let mut sessions = state.host_sessions.lock().expect("host-sessions");
    sessions.retain(|session| !session.connection().is_closed());
    sessions.len() as u32
}

/// Yerel cihaz ve host durumu — ThisDevice ekrani bunu poll/stream ile tazeler.
pub fn local_device_info() -> anyhow::Result<LocalDeviceDto> {
    let state = require_state()?;
    let pairing_status = pin_status_text(state.pairing.pin_status()).to_string();
    let pin = if pairing_status == "valid" {
        state.pairing_pin.lock().expect("pairing-pin").clone().unwrap_or_default()
    } else {
        String::new()
    };
    let device_name = state.device_name.lock().expect("device-name").clone();
    Ok(LocalDeviceDto {
        peer_id_hex: peer_debug_hex(&state.endpoint.local_peer()),
        device_name,
        platform: std::env::consts::OS.to_string(),
        sharing_enabled: state.host_enabled.load(Ordering::Relaxed),
        active_sessions: active_host_session_count(&state),
        pairing_status,
        pairing_pin: pin,
    })
}

/// Kalici trust kayitlari. Revoke edilmis kayitlar da tasinar; UI filtreler.
pub fn trusted_peer_list() -> anyhow::Result<Vec<TrustedPeerDto>> {
    let state = require_state()?;
    let mut records = state.trusted.records()
        .map_err(|e| anyhow::anyhow!("trust records: {e}"))?;
    records.sort_by_key(|record| record.public_key.to_hex());
    Ok(records.into_iter().map(|record| TrustedPeerDto {
        peer_id_hex: record.public_key.to_hex(),
        name: record.metadata.name,
        paired_at_unix: record.metadata.paired_at as i64,
        last_used_unix: record.metadata.last_used as i64,
        revoked: record.metadata.revoked,
    }).collect())
}

/// Trust kaydini siler ve o peer'in iki yonlu acik oturumlarini kapatir.
pub async fn revoke_trusted_peer(peer_hex: String) -> anyhow::Result<bool> {
    let state = require_state()?;
    let peer_id: riflo_net::PeerId = peer_hex.trim().parse()
        .map_err(|e| anyhow::anyhow!("gecersiz peer id: {e}"))?;
    let key = riflo_crypto::DevicePublicKey::from_bytes(peer_id.as_bytes())
        .map_err(|e| anyhow::anyhow!("gecersiz peer key: {e}"))?;
    let removed = state.trusted.revoke(&key)
        .map_err(|e| anyhow::anyhow!("trust revoke: {e}"))?;

    if let Some(session) = session_slot().lock().expect("l").clone() {
        if session.connection().remote_peer() == peer_id {
            session.shutdown();
            *session_slot().lock().expect("l") = None;
        }
    }
    for session in state.host_sessions.lock().expect("host-sessions").iter() {
        if session.connection().remote_peer() == peer_id {
            session.shutdown();
        }
    }
    let _ = state.host_events.send(HostEvent {
        kind: "trust_changed",
        peer_id_hex: peer_hex,
        name: String::new(),
    });
    Ok(removed)
}

fn emit_host_event(state: &SpikeState, kind: &'static str, peer: riflo_net::PeerId) {
    let peer_id_hex = peer_debug_hex(&peer);
    let name = state.trusted.records().ok()
        .and_then(|records| records.into_iter().find_map(|record| {
            (record.public_key.as_bytes() == peer.as_bytes()).then_some(record.metadata.name)
        }))
        .unwrap_or_default();
    let _ = state.host_events.send(HostEvent { kind, peer_id_hex, name });
}

/// Inbound pairing/session degisimleri — shell trust listesini ve host kartini tazeler.
pub fn watch_host_events(sink: StreamSink<HostEventDto>) {
    let Ok(state) = require_state() else { return };
    let mut rx = state.host_events.subscribe();
    spike_runtime().spawn(async move {
        loop {
            match rx.recv().await {
                Ok(event) => {
                    if sink.add(HostEventDto {
                        kind: event.kind.to_string(),
                        peer_id_hex: event.peer_id_hex,
                        name: event.name,
                    }).is_err() {
                        break;
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    });
}

fn spawn_inbound_host_session(connection: riflo_net::RifloConnection, state: Arc<SpikeState>) {
    let peer = connection.remote_peer();
    let device_name = state.device_name.lock().expect("device-name").clone();
    spike_runtime().spawn(async move {
        // Not: ekran capture/encoder pipeline'i Faz 2 video diliminin konusu. Bu
        // HostSession transport+control handshake'i gercektir; media gönderen yoktur.
        let session = riflo_net::HostSession::new(
            connection,
            Arc::new(riflo_net::NoopEncoderControl),
            Box::new(|_| {}),
            Box::new(|_| {}),
            1100,
            Box::new(|_| {}),
            &device_name,
        ).await;
        let session = match session {
            Ok(session) => Arc::new(session),
            Err(e) => {
                dbglog(&format!("host: session kurulamadi {e}"));
                return;
            }
        };
        if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()) {
            let _ = state.trusted.touch(&key);
        }
        state.host_sessions.lock().expect("host-sessions").push(Arc::clone(&session));
        emit_host_event(&state, "session_started", peer);
        while !session.connection().is_closed() {
            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        }
        session.shutdown();
        state.host_sessions.lock().expect("host-sessions")
            .retain(|item| !Arc::ptr_eq(item, &session));
        emit_host_event(&state, "session_ended", peer);
    });
}

fn host_accept_loop(state: Arc<SpikeState>) -> tokio::task::JoinHandle<()> {
    spike_runtime().spawn(async move {
        let host_pub = *state.identity.public_key().as_bytes();
        loop {
            if !state.host_enabled.load(Ordering::Relaxed) {
                return;
            }
            let candidate = match state.endpoint.accept().await {
                Ok(connection) => connection,
                Err(_) => return,
            };
            if !state.host_enabled.load(Ordering::Relaxed) {
                candidate.close(6, b"remote access disabled");
                return;
            }
            let peer = candidate.remote_peer();
            let trusted_key = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()).ok();
            let is_trusted = trusted_key.as_ref().is_some_and(|key| state.trusted.contains(key));
            let host_name = state.device_name.lock().expect("device-name").clone();

            if is_trusted {
                if candidate.is_closed() {
                    continue;
                }
                // Ters asimetri: peer bizde trusted ama o bizi unutmus olabilir.
                // Ilk stream Pairing ise pairing akisina ver; degilse pushback ile session.
                let probe = tokio::time::timeout(
                    std::time::Duration::from_millis(2000),
                    candidate.accept_bi_stream(),
                ).await;
                match probe {
                    Ok(Ok((kind, send, recv))) => {
                        if kind == riflo_protocol::StreamKind::Pairing {
                            let paired = riflo_net::handle_pairing_stream(
                                &candidate,
                                &state.pairing,
                                &state.trusted,
                                &host_pub,
                                &host_name,
                                send,
                                recv,
                            ).await.unwrap_or(false);
                            if paired {
                                *state.pairing_pin.lock().expect("pairing-pin") = None;
                                emit_host_event(&state, "paired", peer);
                            }
                            continue;
                        }
                        candidate.pushback_bi_stream(kind, send, recv).await;
                    }
                    Ok(Err(_)) => continue,
                    Err(_) => {}
                }
                spawn_inbound_host_session(candidate, Arc::clone(&state));
                continue;
            }

            if state.pairing.is_armed() {
                let paired = riflo_net::handle_pairing_connection(
                    &candidate,
                    &state.pairing,
                    &state.trusted,
                    &host_pub,
                    &host_name,
                ).await.unwrap_or(false);
                if paired {
                    *state.pairing_pin.lock().expect("pairing-pin") = None;
                    emit_host_event(&state, "paired", peer);
                } else {
                    candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
                }
            } else {
                candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
            }
        }
    })
}

fn ensure_host_accept_loop(state: &Arc<SpikeState>) {
    let mut guard = state.accept_task.lock().expect("accept-task");
    if guard.as_ref().is_some_and(|task| !task.is_finished()) {
        return;
    }
    *guard = Some(host_accept_loop(Arc::clone(state)));
}

/// Sharing toggle: mDNS advertise + inbound pairing accept loop.
/// Media capture bu dilimde yok; trusted session transport seviyesinde kabul edilir.
pub async fn set_sharing_enabled(enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    if enabled {
        if state.host_enabled.load(Ordering::Relaxed) {
            return Ok(());
        }
        let ports = state.endpoint.socket_ports()
            .ok_or_else(|| anyhow::anyhow!("endpoint socket portu yok"))?;
        let device_name = state.device_name.lock().expect("device-name").clone();
        let advertiser = riflo_net::MdnsAdvertiser::start(
            state.endpoint.local_peer(),
            ports,
            &device_name,
            None,
        ).map_err(|e| anyhow::anyhow!("mdns advertise: {e}"))?;
        *state.advertiser.lock().expect("advertiser") = Some(advertiser);
        state.host_enabled.store(true, Ordering::Relaxed);
        ensure_host_accept_loop(&state);
        dbglog("host: sharing acildi");
        return Ok(());
    }

    state.host_enabled.store(false, Ordering::Relaxed);
    *state.advertiser.lock().expect("advertiser") = None;
    if let Some(task) = state.accept_task.lock().expect("accept-task").take() {
        task.abort();
    }
    for session in state.host_sessions.lock().expect("host-sessions").iter() {
        session.shutdown();
    }
    state.pairing.disarm();
    *state.pairing_pin.lock().expect("pairing-pin") = None;
    dbglog("host: sharing kapandi");
    Ok(())
}

/// Inbound pairing icin tek kullanimlik 6 haneli kod uretir (2 dk TTL).
pub fn begin_pairing() -> anyhow::Result<String> {
    let state = require_state()?;
    if !state.host_enabled.load(Ordering::Relaxed) {
        return Err(anyhow::anyhow!("uzaktan erisim kapali"));
    }
    let pin = state.pairing.arm(120)
        .map_err(|e| anyhow::anyhow!("pairing arm: {e}"))?;
    *state.pairing_pin.lock().expect("pairing-pin") = Some(pin.clone());
    Ok(pin)
}

pub fn end_pairing() -> anyhow::Result<()> {
    let state = require_state()?;
    state.pairing.disarm();
    *state.pairing_pin.lock().expect("pairing-pin") = None;
    Ok(())
}

pub fn pairing_status() -> anyhow::Result<String> {
    let state = require_state()?;
    Ok(pin_status_text(state.pairing.pin_status()).to_string())
}

/// QR payload — LAN ip/port alanlari native host'a ozgu; id+pin internet yolunu acar.
pub fn pairing_qr_payload() -> anyhow::Result<String> {
    let state = require_state()?;
    let pin = state.pairing_pin.lock().expect("pairing-pin").clone()
        .ok_or_else(|| anyhow::anyhow!("aktif pairing kodu yok"))?;
    Ok(format!(
        "riflo://pair?v=1&id={}&pin={}",
        peer_debug_hex(&state.endpoint.local_peer()),
        pin
    ))
}

use crate::frb_generated::StreamSink;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};

// Dahili medya koprusu dart'a acilmaz — ignore olmadan codegen pub(super)
// tipleri opaque wrapper'lara donusturup bozuk binding uretir.
#[flutter_rust_bridge::frb(ignore)]
mod host_media;
#[flutter_rust_bridge::frb(ignore)]
mod settings;

/// FRB 2.11.1'in Dart tarafinda cancellation bildirimi yok; iptal edilen
/// async-generator ancak porta yeni bir mesaj gelince uyanir. Seyrek event'li
/// stream'lerde bu mesaj keepalive ile garanti edilir. Gercek event'ler
/// akarken timeout hic devreye girmez, dolayisiyla ek trafik uretilmez.
const STREAM_LIVENESS_INTERVAL: std::time::Duration = std::time::Duration::from_millis(500);
/// Host event keepalive'i mevcut Dart dinleyicisinde kind filtresiz refresh
/// tetikliyor; app-omru boyunca 2Hz UI tazeleme yaratmamak icin daha seyrek.
/// Bu stream'in cancel'i production'da await edilmiyor; amac bounded cleanup.
const HOST_STREAM_LIVENESS_INTERVAL: std::time::Duration = std::time::Duration::from_secs(5);

/// Video wire sozlesmesinde statik ekran bile periyodik frame uretir; bu
/// suredir suskun bir frame stream'i canli sayilmaz. Sahte frame basmak
/// Dart tarafindaki stall watchdog'unu bozardi; bunun yerine stream acikca
/// kapatilir ve oturum olumu kabul edilip kapatilir.
const FRAME_STREAM_IDLE_CLOSE: std::time::Duration = std::time::Duration::from_secs(5);
const FIRST_FRAME_IDLE_CLOSE: std::time::Duration = std::time::Duration::from_secs(15);
const FRAME_STREAM_GUARD_INTERVAL: std::time::Duration = std::time::Duration::from_millis(100);

fn spike_runtime() -> &'static tokio::runtime::Runtime {
    use std::sync::OnceLock;
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| tokio::runtime::Runtime::new().expect("spike runtime"))
}

#[cfg(target_os = "windows")]
fn dbglog_path() -> PathBuf {
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("riflo-flutter-dbg.log")
}

#[cfg(not(target_os = "windows"))]
fn dbglog_path() -> PathBuf {
    PathBuf::from("/tmp/riflo-flutter-dbg.log")
}

fn dbglog(msg: &str) {
    use std::io::Write;
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(dbglog_path())
    {
        let _ = writeln!(f, "{}", msg);
    }
}

/// Windows GUI sürecinde stdout/stderr kapalı bir pipe olabilir; Rust'ın
/// `eprintln!`/`println!` makroları yazım hatasında panic eder. riflo-net'in
/// sıradan session logları iş mantığını öldürmemeli — stdio'yu küçük bir log
/// dosyasına bağla.
#[cfg(target_os = "windows")]
fn ensure_windows_stdio_redirected() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        use windows::Win32::Storage::FileSystem::{
            CREATE_ALWAYS, CreateFileW, FILE_ATTRIBUTE_NORMAL, FILE_GENERIC_WRITE, FILE_SHARE_MODE,
            FILE_SHARE_READ, FILE_SHARE_WRITE,
        };
        use windows::Win32::System::Console::{STD_ERROR_HANDLE, STD_OUTPUT_HANDLE, SetStdHandle};

        let path = app_data_dir().join("riflo-flutter-stdio.log");
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let wide: Vec<u16> = path
            .as_os_str()
            .to_string_lossy()
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect();
        let share_mode = FILE_SHARE_MODE(FILE_SHARE_READ.0 | FILE_SHARE_WRITE.0);
        let handle = unsafe {
            CreateFileW(
                windows::core::PCWSTR(wide.as_ptr()),
                FILE_GENERIC_WRITE.0,
                share_mode,
                None,
                CREATE_ALWAYS,
                FILE_ATTRIBUTE_NORMAL,
                None,
            )
        };
        match handle {
            Ok(handle) => {
                let stderr = unsafe { SetStdHandle(STD_ERROR_HANDLE, handle) };
                let stdout = unsafe { SetStdHandle(STD_OUTPUT_HANDLE, handle) };
                if stderr.is_err() || stdout.is_err() {
                    dbglog("stdio: windows stdout/stderr log dosyasina baglanamadi");
                }
            }
            Err(err) => dbglog(&format!("stdio: windows log dosyasi acilamadi: {err}")),
        }
    });
}

#[cfg(not(target_os = "windows"))]
fn ensure_windows_stdio_redirected() {}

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
#[derive(Clone)]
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

fn local_peer_hex_or_empty() -> String {
    spike_state()
        .lock()
        .expect("state")
        .as_ref()
        .map(|state| peer_debug_hex(&state.endpoint.local_peer()))
        .unwrap_or_default()
}

/// Legacy DeviceDto stream'inin kind alani yok; keepalive icin gercek yerel
/// cihaz kimligi kullanilir. Bu API yalniz spike harness'lerinde kaldi —
/// production shell kind alanli watch_device_events'i kullanir.
fn legacy_device_keepalive() -> DeviceDto {
    let (name, platform) = spike_state()
        .lock()
        .expect("state")
        .as_ref()
        .map(|state| {
            (
                state.device_name.lock().expect("device-name").clone(),
                std::env::consts::OS.to_string(),
            )
        })
        .unwrap_or_else(|| (String::new(), String::new()));
    DeviceDto {
        peer_id_hex: local_peer_hex_or_empty(),
        name,
        platform,
        addrs: Vec::new(),
    }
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
        let mut last_device = None;
        loop {
            match tokio::time::timeout(STREAM_LIVENESS_INTERVAL, browser.next_peer()).await {
                Ok(Ok(peer)) => {
                    let dto = DeviceDto {
                        peer_id_hex: peer_debug_hex(&peer.peer_id),
                        name: peer.device_name.clone().unwrap_or_default(),
                        platform: peer.platform.clone().unwrap_or_default(),
                        addrs: peer.direct_addrs.iter().map(|a| a.to_string()).collect(),
                    };
                    last_device = Some(dto.clone());
                    if sink.add(dto).is_err() {
                        dbglog("watch_devices: sink add hatasi");
                        break;
                    }
                }
                Ok(Err(e)) => {
                    dbglog(&format!("watch_devices: next_peer HATA {:?}", e));
                    break;
                }
                Err(_) => {
                    let heartbeat = last_device.clone().unwrap_or_else(legacy_device_keepalive);
                    if sink.add(heartbeat).is_err() {
                        dbglog("watch_devices: keepalive sonrasi sink kapali");
                        break;
                    }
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
    /// Yalniz `chat` kind'i tasir; diger kind'lerde bos.
    text: String,
    /// Yalniz `approval_request` icin gecerli korelasyon id'si.
    approval_id: u32,
}

struct SpikeState {
    endpoint: riflo_net::RifloEndpoint,
    client_connector: riflo_net::ClientConnector,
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
    host_media: host_media::HostMediaState,
    host_events: tokio::sync::broadcast::Sender<HostEvent>,
    /// PairingState PIN'i guvenlik geregi geri okutamaz; yalnizca UI'da gostermek
    /// icin arm aninda uretilen kopya burada tutulur. Kullanilinca/disarm'da silinir.
    pairing_pin: StdMutex<Option<String>>,
    settings_store: settings::HostSettingsStore,
    require_approval: AtomicBool,
    privacy_shield: AtomicBool,
    keep_awake: AtomicBool,
    clipboard_sync: Arc<AtomicBool>,
    next_approval_id: AtomicU32,
    approval_waiters: StdMutex<HashMap<u32, tokio::sync::oneshot::Sender<bool>>>,
    /// Broadcast stream'e henüz abone olmayan UI'nin kaçırmaması gereken açık
    /// approval request metadata'sı. watch_host_events abonelikte replay eder.
    approval_requests: StdMutex<HashMap<u32, (String, String)>>,
}

/// Dart tarafina giden kesif event'i — found/lost ayrimi offline state icin sart.
/// `keepalive` yalniz FRB cancellation liveness mesajidir; cihaz state'i tasimaz.
pub struct DeviceEventDto {
    pub kind: String,
    pub peer_id_hex: String,
    pub name: String,
    pub platform: String,
    pub addrs: Vec<String>,
    pub mac_hex: String,
}

/// FRB cancellation uyandirma mesaji. Production directory yerel peer'i event
/// uygulamadan once filtreler; ham dinleyiciler bilinmeyen kind'i yoksayabilir.
/// Herhangi bir mesaj iptal edilen Dart async-generator'unu uyandirir — amac
/// UI state'i degistirmek degil portu bir kez tikmaktir.
fn device_event_keepalive() -> DeviceEventDto {
    DeviceEventDto {
        kind: "keepalive".to_string(),
        peer_id_hex: local_peer_hex_or_empty(),
        name: String::new(),
        platform: String::new(),
        addrs: Vec::new(),
        mac_hex: String::new(),
    }
}

/// Kalici trust kaydi — Settings ve "Bu Mac" listeleri bununla birleşir.
pub struct TrustedPeerDto {
    pub peer_id_hex: String,
    pub name: String,
    pub paired_at_unix: i64,
    pub last_used_unix: i64,
    pub revoked: bool,
    pub allows_without_approval: bool,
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

/// Ici host accept loop'undan gelen asenkron degisimler. `keepalive` state
/// degisimi degil, FRB cancellation liveness mesajidir.
pub struct HostEventDto {
    pub kind: String,
    pub peer_id_hex: String,
    pub name: String,
    /// Yalniz `chat` kind'inda uzak client'in mesaji; diger kind'lerde bos.
    pub text: String,
    /// `approval_request` icin resolve cagrisinin korelasyon id'si.
    pub approval_id: u32,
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
        return PathBuf::from(home)
            .join(".local")
            .join("share")
            .join("riflo-flutter");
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
    let fallback = if trimmed.is_empty() {
        "Riflo device"
    } else {
        trimmed
    };
    let mut end = fallback.len().min(riflo_protocol::MAX_DEVICE_NAME_LEN);
    while !fallback.is_char_boundary(end) {
        end -= 1;
    }
    fallback[..end].to_owned()
}

async fn ensure_spike_state(device_name: Option<String>) -> anyhow::Result<Arc<SpikeState>> {
    ensure_windows_stdio_redirected();
    if let Some(existing) = spike_state().lock().expect("state").as_ref() {
        if let Some(name) = device_name {
            *existing.device_name.lock().expect("device-name") = sanitized_device_name(&name);
        }
        return Ok(Arc::clone(existing));
    }

    // Flutter kimliği henüz yoksa legacy winapp'in kimlik+trust state'ini bir kez
    // taşı. Explicit RIFLO_*_FILE harness override'ları varken production path'ler
    // bilinçli olarak izole sayılır ve migration atlanır.
    #[cfg(target_os = "windows")]
    if settings::migration_is_supported_for_current_paths() {
        match settings::migrate_legacy_state(
            &settings::legacy_data_dir(),
            &identity_path(),
            &trust_path(),
        ) {
            Ok(outcome) if outcome.identity_copied => dbglog(&format!(
                "migration: legacy identity+trust tasindi ({} trust kaydi)",
                outcome.trust_records
            )),
            Ok(_) => {}
            Err(err) => dbglog(&format!("migration: legacy state tasima hatasi: {err}")),
        }
    }

    let settings_path = app_data_dir().join("ui-settings.json");
    let settings_store = settings::HostSettingsStore::new(settings_path);
    let persisted_settings = settings_store.load();

    let store = riflo_crypto::FileIdentityStore::new(identity_path());
    let identity = riflo_crypto::IdentityStore::load_or_create(&store)
        .map_err(|e| anyhow::anyhow!("identity: {e}"))?;
    let trusted = Arc::new(riflo_crypto::TrustedPeers::persistent_file(trust_path()));
    trusted
        .load()
        .map_err(|e| anyhow::anyhow!("trust load: {e}"))?;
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
    let network_mode = if persisted_settings.lan_only {
        riflo_net::NetworkMode::LanOnly
    } else {
        riflo_net::NetworkMode::Internet
    };
    let config = riflo_net::EndpointConfig::new(identity.clone(), network_mode, policy);
    let endpoint = riflo_net::RifloEndpoint::bind(config).await?;
    let client_connector = riflo_net::ClientConnector::new(endpoint.clone());
    let peer_hex = peer_debug_hex(&endpoint.local_peer());
    let (host_events, _) = tokio::sync::broadcast::channel(64);
    let state = Arc::new(SpikeState {
        endpoint,
        client_connector,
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
        host_media: host_media::HostMediaState::new(),
        host_events,
        pairing_pin: StdMutex::new(None),
        settings_store,
        require_approval: AtomicBool::new(true),
        privacy_shield: AtomicBool::new(persisted_settings.privacy_shield),
        keep_awake: AtomicBool::new(persisted_settings.keep_awake),
        clipboard_sync: Arc::new(AtomicBool::new(persisted_settings.clipboard_sync)),
        next_approval_id: AtomicU32::new(1),
        approval_waiters: StdMutex::new(HashMap::new()),
        approval_requests: StdMutex::new(HashMap::new()),
    });
    state
        .host_media
        .set_clipboard_sync(persisted_settings.clipboard_sync);
    *spike_state().lock().expect("state") = Some(Arc::clone(&state));
    dbglog(&format!("init_spike: endpoint kuruldu {peer_hex}"));
    if persisted_settings.sharing_enabled {
        if let Err(err) = set_sharing_enabled(true).await {
            dbglog(&format!("settings: persisted sharing acilamadi: {err}"));
        }
    }
    // Registry kendisi kalıcıdır; bu bootstrap yalnızca executable path'i reinstall/
    // update ile değiştiyse kullanıcının kayıtlı tercihini güncel exe'ye onarır.
    #[cfg(target_os = "windows")]
    if persisted_settings.start_at_boot && !riflo_host_win::autostart_is_enabled() {
        if let Err(err) = riflo_host_win::autostart_set_enabled(true) {
            dbglog(&format!("settings: autostart bootstrap hatasi: {err}"));
        }
    }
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
        let mut last_device = None;
        loop {
            match tokio::time::timeout(STREAM_LIVENESS_INTERVAL, browser.next_peer()).await {
                Ok(Ok(peer)) => {
                    let hex = peer_debug_hex(&peer.peer_id);
                    if let Some(state) = spike_state().lock().expect("state").as_ref() {
                        state
                            .discovered
                            .lock()
                            .expect("disc")
                            .insert(hex.clone(), peer.clone());
                    }
                    let dto = DeviceDto {
                        peer_id_hex: hex,
                        name: peer.device_name.clone().unwrap_or_default(),
                        platform: peer.platform.clone().unwrap_or_default(),
                        addrs: peer.direct_addrs.iter().map(|a| a.to_string()).collect(),
                    };
                    last_device = Some(dto.clone());
                    if sink.add(dto).is_err() {
                        break;
                    }
                }
                Ok(Err(_)) => break,
                Err(_) => {
                    let heartbeat = last_device.clone().unwrap_or_else(legacy_device_keepalive);
                    if sink.add(heartbeat).is_err() {
                        break;
                    }
                }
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
        let mut ready = device_event_keepalive();
        ready.kind = "ready".into();
        if sink.add(ready).is_err() {
            return;
        }
        loop {
            let event =
                match tokio::time::timeout(STREAM_LIVENESS_INTERVAL, browser.next_event()).await {
                    Ok(Ok(event)) => event,
                    Ok(Err(e)) => {
                        dbglog(&format!("watch-events: next_event HATA {:?}", e));
                        break;
                    }
                    Err(_) => {
                        if sink.add(device_event_keepalive()).is_err() {
                            break;
                        }
                        continue;
                    }
                };
            let dto = match event {
                riflo_net::BrowseEvent::Found(peer) => {
                    let hex = peer_debug_hex(&peer.peer_id);
                    let addrs: Vec<String> =
                        peer.direct_addrs.iter().map(|a| a.to_string()).collect();
                    let mac_hex: String = peer
                        .mac
                        .map(|mac| mac.iter().map(|b| format!("{b:02x}")).collect())
                        .unwrap_or_default();
                    if !mac_hex.is_empty() {
                        remember_wol_candidate(&hex, &mac_hex, &addrs);
                    }
                    if let Some(state) = spike_state().lock().expect("state").as_ref() {
                        state
                            .discovered
                            .lock()
                            .expect("disc")
                            .insert(hex.clone(), peer.clone());
                        if let Some(service) = &peer.service_name {
                            state
                                .service_peers
                                .lock()
                                .expect("service-peers")
                                .insert(service.clone(), hex.clone());
                        }
                    }
                    DeviceEventDto {
                        kind: "found".to_string(),
                        peer_id_hex: hex,
                        name: peer.device_name.clone().unwrap_or_default(),
                        platform: peer.platform.clone().unwrap_or_default(),
                        addrs,
                        mac_hex,
                    }
                }
                riflo_net::BrowseEvent::Lost(fullname) => {
                    let peer_hex =
                        spike_state()
                            .lock()
                            .expect("state")
                            .as_ref()
                            .and_then(|state| {
                                let hex = state
                                    .service_peers
                                    .lock()
                                    .expect("service-peers")
                                    .remove(&fullname);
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

async fn pair_peer(
    state: Arc<SpikeState>,
    peer: riflo_net::DiscoveredPeer,
    pin: String,
) -> anyhow::Result<String> {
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
        if let Ok(key) =
            riflo_crypto::DevicePublicKey::from_bytes(connection.remote_peer().as_bytes())
        {
            let fallback = peer.device_name.clone().unwrap_or_default();
            let name = if outcome.host_name.is_empty() {
                fallback
            } else {
                outcome.host_name.clone()
            };
            let _ = state.trusted.trust_with_name(key, &name);
        }
        Ok(format!("accepted:{}", outcome.host_name))
    } else {
        Ok("rejected".to_string())
    }
}

/// Pairing: kesfedilmis peer'a connect + client_pair + trust kaydi.
pub async fn pair_device(peer_hex: String, pin: String) -> anyhow::Result<String> {
    let state = spike_state()
        .lock()
        .expect("state")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("init_spike once cagirilmali"))?;
    let peer = state
        .discovered
        .lock()
        .expect("disc")
        .get(&peer_hex)
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("peer kesfedilmedi: {peer_hex}"))?;
    pair_peer(state, peer, pin).await
}

/// Internet yoluyla pairing — direct adres yok; iroh discovery/relay peer id'den cozer.
pub async fn pair_remote_device(peer_hex: String, pin: String) -> anyhow::Result<String> {
    let state = spike_state()
        .lock()
        .expect("state")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("init_spike once cagirilmali"))?;
    let peer_id: riflo_net::PeerId = peer_hex
        .trim()
        .parse()
        .map_err(|e| anyhow::anyhow!("gecersiz peer id: {e}"))?;
    let peer = state
        .discovered
        .lock()
        .expect("disc")
        .get(&peer_hex)
        .cloned()
        .unwrap_or_else(|| riflo_net::DiscoveredPeer::remote(peer_id));
    pair_peer(state, peer, pin).await
}

// --- Faz 2b: connect + video frame stream ---

pub struct FrameDto {
    pub data: Vec<u8>,
    pub keyframe: bool,
    pub seq: u32,
}

/// Frame stream'i icin iki korumayi tek yerde toplar:
/// 1. Dart subscription cancel sonrasi ilk mesaj portu kapatir; ikinci add
///    hatasi sink_open=false olur ve artik medya tuketicisi kalmayan oturum
///    kapatilir (reconnect'teki eski-session zombisi sinifi).
/// 2. QUIC/encoder suskunlugu wire sozlesmesine gore olum oldugunda stream'e
///    acik close gonderilir — sahte frame basilmadigindan Dart stall
///    watchdog'unun liveness sinyali bozulmaz.
fn spawn_frame_stream_guard(
    session: Arc<riflo_net::ClientSession>,
    sink_open: Arc<AtomicBool>,
    last_frame_ns: Arc<AtomicU64>,
) {
    spike_runtime().spawn(async move {
        let started_ns = riflo_net::monotonic_time_ns();
        let mut ticks = tokio::time::interval(FRAME_STREAM_GUARD_INTERVAL);
        ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            ticks.tick().await;
            let sink_failed = !sink_open.load(Ordering::Relaxed);
            let connection_closed = session.connection().is_closed();
            let last = last_frame_ns.load(Ordering::Relaxed);
            let reference = if last == 0 { started_ns } else { last };
            let idle_close_ns = if last == 0 { FIRST_FRAME_IDLE_CLOSE } else { FRAME_STREAM_IDLE_CLOSE }
                .as_nanos() as u64;
            let idle = riflo_net::monotonic_time_ns().saturating_sub(reference) >= idle_close_ns;
            if sink_failed || connection_closed || idle {
                // Session task'leri abort edilince frame callback icindeki sink
                // duser; FRB'nin StreamSinkCloser'i son drop'ta Dart tarafina
                // close-stream gonderir. Boylece private CloseStream encoding'ine
                // ya da sahte FrameDto heartbeat'ine gerek kalmaz.
                session.shutdown();
                break;
            }
        }
    });
}

static FRAME_COUNT: AtomicU32 = AtomicU32::new(0);

/// Ownership state for the single client-connect chain owned by this bridge.
///
/// FRB stream calls are fire-and-forget from Dart's perspective: cancelling the
/// Dart subscription cannot cancel the Rust handshake future. The generation is
/// therefore the terminal cancellation token. `disconnect_device` invalidates it,
/// and a late handshake completion must shutdown instead of installing a zombie
/// session into the global slot.
struct ClientConnectControl {
    generation: u64,
    target: Option<riflo_net::PeerId>,
    cancel: tokio::sync::watch::Sender<bool>,
}

#[flutter_rust_bridge::frb(ignore)]
impl Default for ClientConnectControl {
    fn default() -> Self {
        let (cancel, _) = tokio::sync::watch::channel(false);
        Self {
            generation: 0,
            target: None,
            cancel,
        }
    }
}

fn client_connect_control() -> &'static StdMutex<ClientConnectControl> {
    use std::sync::OnceLock;
    static CONTROL: OnceLock<StdMutex<ClientConnectControl>> = OnceLock::new();
    CONTROL.get_or_init(|| StdMutex::new(ClientConnectControl::default()))
}

fn begin_client_connect() -> (u64, tokio::sync::watch::Receiver<bool>) {
    let mut control = client_connect_control().lock().expect("connect-control");
    // Supersede semantics apply even before peer resolution: the previous
    // attempt's application token must not survive a newer connect call.
    let _ = control.cancel.send(true);
    let (cancel, cancel_rx) = tokio::sync::watch::channel(false);
    control.cancel = cancel;
    control.generation += 1;
    control.target = None;
    (control.generation, cancel_rx)
}

fn set_client_connect_target(generation: u64, peer: riflo_net::PeerId) -> bool {
    let mut control = client_connect_control().lock().expect("connect-control");
    if control.generation != generation {
        return false;
    }
    control.target = Some(peer);
    true
}

fn client_connect_generation_current(generation: u64) -> bool {
    client_connect_control()
        .lock()
        .expect("connect-control")
        .generation
        == generation
}

fn invalidate_client_connect() -> Option<riflo_net::PeerId> {
    let mut control = client_connect_control().lock().expect("connect-control");
    control.generation += 1;
    let _ = control.cancel.send(true);
    control.target.take()
}

fn clear_client_connect_target(generation: u64) {
    let mut control = client_connect_control().lock().expect("connect-control");
    if control.generation == generation {
        control.target = None;
    }
}

/// Bagli oturumdan bugune kadar alinan video frame sayisi.
pub fn video_frame_count() -> u32 {
    FRAME_COUNT.load(Ordering::Relaxed)
}

/// Trusted peer'a baglanir, video frame'lerini sink'e aktarir.
/// Her frame ham HEVC bitstream (annexb) — decode dart tarafinda degil
/// ileride native texture ile yapilacak; bu spike'ta akis kaniti.
pub async fn connect_device(
    peer_hex: String,
    sink: StreamSink<FrameDto>,
) -> anyhow::Result<String> {
    *connect_error_slot().lock().expect("connect-error") = None;
    let (generation, cancel_rx) = begin_client_connect();
    let result = connect_device_inner(peer_hex, sink, generation, cancel_rx).await;
    if result.is_ok() {
        clear_client_connect_target(generation);
    }
    if let Err(error) = &result {
        // A superseded attempt must not overwrite the diagnostic of the newer
        // chain. FRB stream errors are otherwise invisible to Dart.
        if client_connect_generation_current(generation) {
            *connect_error_slot().lock().expect("connect-error") = Some(format!("{error}"));
        }
    }
    result
}

async fn connect_device_inner(
    peer_hex: String,
    sink: StreamSink<FrameDto>,
    connect_generation: u64,
    cancel_rx: tokio::sync::watch::Receiver<bool>,
) -> anyhow::Result<String> {
    let state = spike_state()
        .lock()
        .expect("state")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("init_spike once cagirilmali"))?;
    let peer = state
        .discovered
        .lock()
        .expect("disc")
        .get(&peer_hex)
        .cloned()
        .or_else(|| {
            peer_hex
                .trim()
                .parse::<riflo_net::PeerId>()
                .ok()
                .map(riflo_net::DiscoveredPeer::remote)
        })
        .ok_or_else(|| anyhow::anyhow!("peer kesfedilmedi ve kimlik gecersiz"))?;
    if !set_client_connect_target(connect_generation, peer.peer_id) {
        return Err(anyhow::anyhow!("connect superseded"));
    }

    // The bridge owns exactly one client session. A dead slot is cleanup, a live
    // slot is a hard refusal — replacing it behind the owner's back is how
    // zombie sessions used to accumulate.
    let existing = session_slot().lock().expect("l").clone();
    if let Some(existing) = existing {
        if !existing.connection().is_closed() {
            return Err(anyhow::anyhow!("already connected"));
        }
        existing.shutdown();
        *session_slot().lock().expect("l") = None;
        *input_tx_slot().lock().expect("input-tx") = None;
        *dispatcher_slot().lock().expect("disp") = None;
    }

    let (video_tx, video_rx) = tokio::sync::mpsc::channel(64);
    let (audio_tx, audio_rx) = tokio::sync::mpsc::channel(64);

    let sink_open = Arc::new(AtomicBool::new(true));
    let last_frame_ns = Arc::new(AtomicU64::new(0));
    let frame_cb: riflo_net::FrameCallback = {
        let sink_open = Arc::clone(&sink_open);
        let last_frame_ns = Arc::clone(&last_frame_ns);
        Box::new(move |meta, bytes| {
            FRAME_COUNT.fetch_add(1, Ordering::Relaxed);
            last_frame_ns.store(riflo_net::monotonic_time_ns(), Ordering::Relaxed);
            if !sink_open.load(Ordering::Relaxed) {
                return;
            }
            if sink
                .add(FrameDto {
                    data: bytes.to_vec(),
                    keyframe: meta.keyframe,
                    seq: meta.frame_seq,
                })
                .is_err()
            {
                sink_open.store(false, Ordering::Relaxed);
            }
        })
    };

    // SLICE-B: monitor listesi + pano host->client event bus'a baglanir.
    // cursor callback video slice'inin konusu — dokunulmadi.
    let clipboard_cb: riflo_net::ClipboardCallback = Box::new(move |message| match message {
        riflo_protocol::ClipboardMessage::Text(text) => {
            emit_session_event(SessionEventDto::clipboard_text(text));
        }
        riflo_protocol::ClipboardMessage::ImagePng(png) => {
            emit_session_event(SessionEventDto::clipboard_png(png));
        }
    });
    let monitor_cb: riflo_net::MonitorListCallback = Box::new(move |monitors| {
        emit_session_event(SessionEventDto::monitors(monitors));
    });

    let pipeline = riflo_net::ClientMediaPipeline {
        video_rx,
        audio_rx,
        frame_callback: frame_cb,
        cursor_callback: Box::new(|message| {
            use riflo_protocol::InputMessage;
            match message {
                InputMessage::CursorPosition { x, y } => {
                    emit_session_event(SessionEventDto::cursor_position(x, y));
                }
                InputMessage::CursorShapeRef { hash } => {
                    emit_session_event(SessionEventDto::cursor_shape(hash));
                }
                InputMessage::CursorBitmap {
                    hash,
                    hotspot_x,
                    hotspot_y,
                    width,
                    height,
                    rgba,
                } => {
                    emit_session_event(SessionEventDto::cursor_bitmap(
                        hash, hotspot_x, hotspot_y, width, height, rgba,
                    ));
                }
                _ => {}
            }
        }),
        clipboard_callback: clipboard_cb,
        // Playout zaten riflo-net icinde jitter-buffer + 20ms pacing ile
        // yapiliyor; burada yalnizca dart stream'ine fan-out var. Native
        // render halkasi dart tarafinda beslenir (riflo/audio channel).
        audio_pcm_callback: Box::new(|pcm| emit_audio_pcm(pcm)),
        monitor_list_callback: monitor_cb,
    };
    let connected = state
        .client_connector
        .connect_with_cancellation(
            &peer,
            video_tx,
            audio_tx,
            pipeline,
            riflo_core::ReassemblerConfig::default(),
            cancel_rx,
        )
        .await
        .map_err(|e| anyhow::anyhow!("connect: {e}"))?;
    dbglog("connect_device: session kuruldu");

    if !client_connect_generation_current(connect_generation) {
        connected.session.shutdown();
        return Err(anyhow::anyhow!("connect superseded"));
    }
    *dispatcher_slot().lock().expect("disp") = Some(Arc::clone(&connected.dispatcher));
    let session = connected.session;
    if let Ok(key) =
        riflo_crypto::DevicePublicKey::from_bytes(session.connection().remote_peer().as_bytes())
    {
        let _ = state.trusted.touch(&key);
    }
    let session = Arc::new(session);
    spawn_frame_stream_guard(Arc::clone(&session), sink_open, last_frame_ns);
    setup_file_receiver(session.connection());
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
    // FRB cancellation cannot reach an in-flight handshake. Invalidate the
    // bridge generation first, then cancel the connector attempt so a late ack
    // cannot install a zombie session after the user has disconnected.
    if let Some(peer) = invalidate_client_connect() {
        if let Some(state) = spike_state().lock().expect("state").clone() {
            let _ = state.client_connector.cancel_attempt(&peer);
        }
    }
    if let Some(session) = session_slot().lock().expect("l").take() {
        session.shutdown();
    }
    // SLICE-B: input kanali ve dispatcher slot'u da temizlenir — kapanan oturuma
    // input gitmemeli; yeni connect'te yenileri kurulur
    *input_tx_slot().lock().expect("input-tx") = None;
    *dispatcher_slot().lock().expect("disp") = None;
    pending_file_offers().lock().expect("file-offers").clear();
    Ok(())
}

/// Host'tan acil keyframe ister — CONTROL_REQUEST_KEYFRAME control mesaji.
/// Decoder sikismasi (backpressure) ya da decode hatasi sonrasi recovery icin:
/// dart tarafi recovery moduna girip ilk keyframe'e kadar frame dusururken
/// bu cagri host'un keyframe'i hemen uretmesini saglar — periyodik keyframe
/// interval'i 2sn'ye cikabildiginden recovery latency'sini bu istek belirler.
pub async fn request_keyframe() -> anyhow::Result<()> {
    let session = session_slot()
        .lock()
        .expect("l")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))?;
    session
        .request_keyframe()
        .await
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
    let session = session_slot()
        .lock()
        .expect("l")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))?;
    use riflo_protocol::{InputMessage, KeyAction, MouseButton, MouseMoveMode};
    let messages: Vec<InputMessage> = match kind.as_str() {
        "move" => vec![InputMessage::MouseMove {
            mode: MouseMoveMode::Absolute,
            x,
            y,
        }],
        "left_down" => vec![
            InputMessage::MouseMove {
                mode: MouseMoveMode::Absolute,
                x,
                y,
            },
            InputMessage::MouseButton {
                button: MouseButton::Left,
                action: KeyAction::Down,
            },
        ],
        "left_up" => vec![
            InputMessage::MouseMove {
                mode: MouseMoveMode::Absolute,
                x,
                y,
            },
            InputMessage::MouseButton {
                button: MouseButton::Left,
                action: KeyAction::Up,
            },
        ],
        "right_down" => vec![
            InputMessage::MouseMove {
                mode: MouseMoveMode::Absolute,
                x,
                y,
            },
            InputMessage::MouseButton {
                button: MouseButton::Right,
                action: KeyAction::Down,
            },
        ],
        "right_up" => vec![
            InputMessage::MouseMove {
                mode: MouseMoveMode::Absolute,
                x,
                y,
            },
            InputMessage::MouseButton {
                button: MouseButton::Right,
                action: KeyAction::Up,
            },
        ],
        _ => return Err(anyhow::anyhow!("bilinmeyen input kind: {kind}")),
    };
    for message in messages {
        session
            .send_input(message)
            .await
            .map_err(|e| anyhow::anyhow!("send_input: {e}"))?;
    }
    Ok(())
}

pub async fn send_scroll_input(dx: i32, dy: i32) -> anyhow::Result<()> {
    let session = session_slot()
        .lock()
        .expect("l")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))?;
    session
        .send_input(riflo_protocol::InputMessage::Scroll {
            dx: dx as i16,
            dy: dy as i16,
        })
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
        let action = if self.down {
            KeyAction::Down
        } else {
            KeyAction::Up
        };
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
fn input_tx_slot()
-> &'static StdMutex<Option<tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>>> {
    use std::sync::OnceLock;
    static TX: OnceLock<
        StdMutex<Option<tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>>>,
    > = OnceLock::new();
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
                let is_move = matches!(
                    msg,
                    InputMessage::MouseMove {
                        mode: MouseMoveMode::Absolute,
                        ..
                    }
                );
                if is_move {
                    match rx.try_recv() {
                        Ok(
                            next @ InputMessage::MouseMove {
                                mode: MouseMoveMode::Absolute,
                                ..
                            },
                        ) => {
                            // daha guncel hareket var — bayat olani dus
                            msg = next;
                            continue;
                        }
                        Ok(next) => {
                            if session.send_input(msg).await.is_err() {
                                break 'outer;
                            }
                            msg = next;
                            continue;
                        }
                        Err(_) => {
                            if session.send_input(msg).await.is_err() {
                                break 'outer;
                            }
                            break;
                        }
                    }
                } else {
                    if session.send_input(msg).await.is_err() {
                        break 'outer;
                    }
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
/// - "keepalive": yalniz FRB cancellation liveness mesaji; session state'i tasimaz
#[derive(Clone)]
pub struct SessionEventDto {
    pub kind: String,
    pub text: String,
    pub monitors: Vec<MonitorDto>,
    pub png: Vec<u8>,
    // FAZ4-d: dosya aktarimi alanlari (file_* kind'lari)
    pub transfer_id: u32,
    pub name: String,
    pub size: u64,
    pub done: u64,
    pub total: u64,
    pub status: i32,
    // FAZ4-d: uzak imlec alanlari (cursor_* kind'lari)
    pub x: i32,
    pub y: i32,
    pub hash: u64,
    pub hotspot_x: i32,
    pub hotspot_y: i32,
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

impl SessionEventDto {
    /// Dart tarafindaki bilinmeyen-kind fallback'i sifir baytlik PNG event'ine
    /// donusur ve SessionController bunu bilincli olarak no-op sayar. FRB'nin
    /// cancellation bildirimi olmadigindan bu, sparse broadcast'te portu
    /// uyandiran en ucuz zararsiz mesajdir.
    fn keepalive() -> Self {
        Self::blank("keepalive")
    }

    fn blank(kind: &str) -> Self {
        Self {
            kind: kind.to_string(),
            text: String::new(),
            monitors: Vec::new(),
            png: Vec::new(),
            transfer_id: 0,
            name: String::new(),
            size: 0,
            done: 0,
            total: 0,
            status: 0,
            x: 0,
            y: 0,
            hash: 0,
            hotspot_x: 0,
            hotspot_y: 0,
            width: 0,
            height: 0,
            rgba: Vec::new(),
        }
    }
    fn monitors(list: Vec<riflo_protocol::MonitorInfo>) -> Self {
        let mut event = Self::blank("monitors");
        event.monitors = list.into_iter().map(MonitorDto::from).collect();
        event
    }
    fn chat(text: String) -> Self {
        let mut event = Self::blank("chat");
        event.text = text;
        event
    }
    fn clipboard_text(text: String) -> Self {
        let mut event = Self::blank("clipboard_text");
        event.text = text;
        event
    }
    fn clipboard_png(png: Vec<u8>) -> Self {
        let mut event = Self::blank("clipboard_png");
        event.png = png;
        event
    }
    fn file_offer(transfer_id: u32, name: String, size: u64) -> Self {
        let mut event = Self::blank("file_offer");
        event.transfer_id = transfer_id;
        event.name = name;
        event.size = size;
        event
    }
    fn file_recv_progress(transfer_id: u32, done: u64, total: u64, status: i32) -> Self {
        let mut event = Self::blank("file_recv_progress");
        event.transfer_id = transfer_id;
        event.done = done;
        event.total = total;
        event.status = status;
        event
    }
    fn file_send_progress(transfer_id: u32, done: u64, total: u64) -> Self {
        let mut event = Self::blank("file_send_progress");
        event.transfer_id = transfer_id;
        event.done = done;
        event.total = total;
        event
    }
    fn file_send_done(transfer_id: u32, total: u64, status: i32) -> Self {
        let mut event = Self::blank("file_send_done");
        event.transfer_id = transfer_id;
        event.done = total;
        event.total = total;
        event.status = status;
        event
    }
    fn cursor_position(x: i32, y: i32) -> Self {
        let mut event = Self::blank("cursor_position");
        event.x = x;
        event.y = y;
        event
    }
    fn cursor_shape(hash: u64) -> Self {
        let mut event = Self::blank("cursor_shape");
        event.hash = hash;
        event
    }
    fn cursor_bitmap(
        hash: u64,
        hotspot_x: i16,
        hotspot_y: i16,
        width: u16,
        height: u16,
        rgba: Vec<u8>,
    ) -> Self {
        let mut event = Self::blank("cursor_bitmap");
        event.hash = hash;
        event.hotspot_x = i32::from(hotspot_x);
        event.hotspot_y = i32::from(hotspot_y);
        event.width = u32::from(width);
        event.height = u32::from(height);
        event.rgba = rgba;
        event
    }
}

fn session_event_bus() -> &'static tokio::sync::broadcast::Sender<SessionEventDto> {
    use std::sync::OnceLock;
    static BUS: OnceLock<tokio::sync::broadcast::Sender<SessionEventDto>> = OnceLock::new();
    BUS.get_or_init(|| tokio::sync::broadcast::channel(256).0)
}

fn emit_session_event(event: SessionEventDto) {
    // alici yoksa hata doner — oturum sayfasi acilmadan gelen eventler dusebilir;
    // monitor listesi host tarafindan tekrarlandigi icin kayip tolere edilebilir
    let _ = session_event_bus().send(event);
}

// --- ses playout stream'i: host -> client pcm ---

/// Tek playout tick'inin decode edilmis PCM'i — wire formati sabit:
/// 48kHz stereo interleaved i16, 20ms = 1920 ornek. Jitter buffer + opus decode
/// + 20ms pacing riflo-net ClientSession icindedir; dart tarafi yalnizca
/// native render halkasina iletir. Bos `samples` yalnizca FRB cancellation
/// liveness mesajidir — hicbir gercek frame bos olmaz.
#[derive(Clone)]
pub struct AudioPcmDto {
    pub samples: Vec<i16>,
}

fn audio_pcm_bus() -> &'static tokio::sync::broadcast::Sender<AudioPcmDto> {
    use std::sync::OnceLock;
    static BUS: OnceLock<tokio::sync::broadcast::Sender<AudioPcmDto>> = OnceLock::new();
    // 128 frame ~2.5sn — dart tarafi bu kadar geriye duserse ses zaten
    // anlamsizdir; lagged receiver atlayip guncel frame'e hizalanir.
    BUS.get_or_init(|| tokio::sync::broadcast::channel(128).0)
}

fn emit_audio_pcm(pcm: &[i16]) {
    // alici yoksa send hata doner — session sayfasi kapaliyken playout duser;
    // maliyet yalnizca kisa bir vec kopyasi
    let _ = audio_pcm_bus().send(AudioPcmDto {
        samples: pcm.to_vec(),
    });
}

/// Decode edilmis uzak ses akisi — dart tarafi oturum sayfasi acilirken
/// subscribe olur ve dogrudan native render halkasina forward eder.
pub fn watch_audio_pcm(sink: StreamSink<AudioPcmDto>) {
    let mut rx = audio_pcm_bus().subscribe();
    spike_runtime().spawn(async move {
        loop {
            match tokio::time::timeout(STREAM_LIVENESS_INTERVAL, rx.recv()).await {
                Ok(Ok(frame)) => {
                    if sink.add(frame).is_err() {
                        break;
                    }
                }
                // geride kalindi — atlanan frame'ler glitch olarak duyulur ama
                // latency birikmez; guncel frame'e hizalanmak dogru secimdir
                Ok(Err(tokio::sync::broadcast::error::RecvError::Lagged(_))) => continue,
                Ok(Err(tokio::sync::broadcast::error::RecvError::Closed)) => break,
                Err(_) => {
                    // cancellation uyandirma — gercek frame hic bos olmadigindan
                    // bos vec dart tarafinda no-op sayilir
                    if sink
                        .add(AudioPcmDto {
                            samples: Vec::new(),
                        })
                        .is_err()
                    {
                        break;
                    }
                }
            }
        }
    });
}

/// Session ici event stream'i — dart tarafi oturum sayfasi acilirken subscribe olur.
/// Broadcast: baglanmadan once emit edilenler duser (monitor listesi host'ta
/// tekrarli gonderildigi icin pratik kayip yok).
pub fn watch_session_events(sink: StreamSink<SessionEventDto>) {
    let mut rx = session_event_bus().subscribe();
    spike_runtime().spawn(async move {
        loop {
            match tokio::time::timeout(STREAM_LIVENESS_INTERVAL, rx.recv()).await {
                Ok(Ok(event)) => {
                    if sink.add(event).is_err() {
                        break;
                    }
                }
                Ok(Err(tokio::sync::broadcast::error::RecvError::Lagged(_))) => continue,
                Ok(Err(tokio::sync::broadcast::error::RecvError::Closed)) => break,
                Err(_) => {
                    if sink.add(SessionEventDto::keepalive()).is_err() {
                        break;
                    }
                }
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
    let Some(dispatcher) = dispatcher else {
        return -1.0;
    };
    match dispatcher
        .measure_rtt(std::time::Duration::from_millis(800))
        .await
    {
        Ok(rtt) => rtt.as_secs_f64() * 1000.0,
        Err(_) => -1.0,
    }
}

// --- control-plane API'leri: monitor secimi, kalite, chat, pano ---

fn require_session() -> anyhow::Result<Arc<riflo_net::ClientSession>> {
    session_slot()
        .lock()
        .expect("l")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("aktif oturum yok"))
}

/// Monitor secimi — monitor_id protokol u8'i; 255 span ("Tumu") YALNIZ macOS
/// hostlarda anlamli (Windows host span desteklemez — dart tarafi gizler).
pub async fn session_select_monitor(monitor_id: u32) -> anyhow::Result<()> {
    let session = require_session()?;
    let id = u8::try_from(monitor_id)
        .map_err(|_| anyhow::anyhow!("monitor id aralik disi: {monitor_id}"))?;
    session
        .select_monitor(id)
        .await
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
    session
        .send_quality_profile(quality)
        .await
        .map_err(|e| anyhow::anyhow!("quality: {e}"))
}

/// Sohbet gonder — hata donerse dart tarafi mesaji failed olarak isaretler
/// (apple client'in try? ile yuttugu hata sinifi; slice B yuzeyler).
pub async fn session_send_chat(text: String) -> anyhow::Result<()> {
    let session = require_session()?;
    session
        .send_chat(text)
        .await
        .map_err(|e| anyhow::anyhow!("chat: {e}"))
}

/// Metin panosu client -> host. Imaj (PNG) v1 kapsam disi — protokol hazir.
pub async fn session_send_clipboard_text(text: String) -> anyhow::Result<()> {
    let session = require_session()?;
    session
        .send_clipboard(&riflo_protocol::ClipboardMessage::Text(text))
        .await
        .map_err(|e| anyhow::anyhow!("clipboard: {e}"))
}

// --- Faz 2 slice 2: production shell state, trust ve inbound pairing host'u ---

fn require_state() -> anyhow::Result<Arc<SpikeState>> {
    spike_state()
        .lock()
        .expect("state")
        .clone()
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

/// Aktif istemci sayısı değişiminde veya ilgili ayarlar güncellendiğinde
/// windows-only yerel etkileri tek noktadan uygular.
fn sync_host_presence(state: &SpikeState) {
    let count = active_host_session_count(state) as usize;
    state.host_media.sync_presence(
        count,
        state.privacy_shield.load(Ordering::Relaxed),
        state.keep_awake.load(Ordering::Relaxed),
    );
}

/// Host davranış ayarlarının Dart'a taşınan anlık görüntüsü.
pub struct HostSettingsDto {
    pub sharing_enabled: bool,
    pub clipboard_sync: bool,
    pub lan_only: bool,
    pub require_approval: bool,
    pub privacy_shield: bool,
    pub keep_awake: bool,
    pub start_at_boot: bool,
}

fn persist_host_bool(state: &SpikeState, key: &str, enabled: bool) -> anyhow::Result<()> {
    state
        .settings_store
        .set_bool(key, enabled)
        .map_err(|err| anyhow::anyhow!("ayar kaydedilemedi ({key}): {err}"))
}

pub fn host_settings() -> anyhow::Result<HostSettingsDto> {
    let state = require_state()?;
    #[cfg(target_os = "windows")]
    let start_at_boot = riflo_host_win::autostart_is_enabled();
    #[cfg(not(target_os = "windows"))]
    let start_at_boot = false;
    Ok(HostSettingsDto {
        sharing_enabled: state.host_enabled.load(Ordering::Relaxed),
        clipboard_sync: state.clipboard_sync.load(Ordering::Relaxed),
        lan_only: state.settings_store.load().lan_only,
        require_approval: state.require_approval.load(Ordering::Relaxed),
        privacy_shield: state.privacy_shield.load(Ordering::Relaxed),
        keep_awake: state.keep_awake.load(Ordering::Relaxed),
        start_at_boot,
    })
}

pub async fn set_host_clipboard_sync(enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    persist_host_bool(&state, "clipboard_sync", enabled)?;
    state.clipboard_sync.store(enabled, Ordering::Relaxed);
    state.host_media.set_clipboard_sync(enabled);
    Ok(())
}

pub async fn set_host_lan_only(enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    // Endpoint socket/relay topology'si bind anında kurulur; legacy ayardaki
    // gibi değişiklik persist edilir ve yeniden başlatmada geçerli olur.
    persist_host_bool(&state, "lan_only", enabled)
}

pub async fn set_host_require_approval(enabled: bool) -> anyhow::Result<()> {
    anyhow::ensure!(enabled, "Use a trusted device's access settings to disable its prompt");
    let state = require_state()?;
    persist_host_bool(&state, "require_approval", enabled)?;
    state.require_approval.store(enabled, Ordering::Relaxed);
    Ok(())
}

pub async fn set_host_privacy_shield(enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    persist_host_bool(&state, "privacy_shield", enabled)?;
    state.privacy_shield.store(enabled, Ordering::Relaxed);
    sync_host_presence(&state);
    Ok(())
}

pub async fn set_host_keep_awake(enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    persist_host_bool(&state, "keep_awake", enabled)?;
    state.keep_awake.store(enabled, Ordering::Relaxed);
    sync_host_presence(&state);
    Ok(())
}

pub async fn set_host_start_at_boot(enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    #[cfg(target_os = "windows")]
    {
        let previous = riflo_host_win::autostart_is_enabled();
        riflo_host_win::autostart_set_enabled(enabled)
            .map_err(|err| anyhow::anyhow!("autostart registry: {err}"))?;
        if let Err(err) = persist_host_bool(&state, "start_at_boot", enabled) {
            // Registry ve JSON yarım uygulanmış state'te kalmasın: persistence
            // başarısızsa registry'yi eski değerine döndürmeyi deneriz. Rollback
            // da fail ederse bir sonraki host_settings registry gerçeğini gösterir;
            // sessizce yanlış persistence vaadi vermeyiz.
            let _ = riflo_host_win::autostart_set_enabled(previous);
            return Err(err);
        }
        return Ok(());
    }
    #[cfg(not(target_os = "windows"))]
    {
        if enabled {
            return Err(anyhow::anyhow!(
                "otomatik başlatma yalnızca Windows host'ta destekleniyor"
            ));
        }
        persist_host_bool(&state, "start_at_boot", enabled)
    }
}

/// UI'daki onay kararını bekleyen accept pipeline'ına iletir. Bilinmeyen id
/// (timeout sonrası geç cevap) sessizce false döner; sessiz kabul asla yok.
pub fn resolve_host_approval(approval_id: u32, approved: bool) -> bool {
    let Ok(state) = require_state() else {
        return false;
    };
    let sender = state
        .approval_waiters
        .lock()
        .expect("approval-waiters")
        .remove(&approval_id);
    sender.is_some_and(|sender| sender.send(approved).is_ok())
}

const APPROVAL_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(30);

/// Sharing kapanması/trust revoke sırasında cevapsız prompt'ları güvenlik
/// varsayılanıyla reddeder. Aksi halde kullanıcı sharing'i kapattıktan sonra
/// eski prompt'a İzin vererek yeni oturum açabilirdi.
fn close_pending_approvals(state: &SpikeState, peer_filter: Option<riflo_net::PeerId>) {
    let ids: Vec<u32> = state
        .approval_requests
        .lock()
        .expect("approval-requests")
        .iter()
        .filter_map(|(id, (peer_hex, _))| {
            if let Some(peer) = peer_filter {
                (peer_debug_hex(&peer) == *peer_hex).then_some(*id)
            } else {
                Some(*id)
            }
        })
        .collect();
    for id in ids {
        state
            .approval_requests
            .lock()
            .expect("approval-requests")
            .remove(&id);
        if let Some(sender) = state
            .approval_waiters
            .lock()
            .expect("approval-waiters")
            .remove(&id)
        {
            let _ = sender.send(false);
        }
        let _ = state.host_events.send(HostEvent {
            kind: "approval_closed",
            peer_id_hex: String::new(),
            name: String::new(),
            text: String::new(),
            approval_id: id,
        });
    }
}

/// Close-to-background sırasında approval overlay'i görünmez kalmasın diye
/// runner'ın mevcut ana penceresini geri açar. Runner C++ tarafına dokunmaz;
/// legacy tray/messagebox akışındaki "kullanıcı prompt'u mutlaka görür" gereksinimini
/// Flutter tarafında karşılar.
#[cfg(target_os = "windows")]
fn reveal_main_window_for_approval() {
    use windows::Win32::UI::WindowsAndMessaging::{
        BringWindowToTop, FindWindowW, GetWindowThreadProcessId, IsIconic,
        SW_RESTORE, SW_SHOW, SetForegroundWindow, ShowWindow,
    };
    unsafe {
        let Some(hwnd) = FindWindowW(windows::core::w!("FLUTTER_RUNNER_WIN32_WINDOW"), windows::core::w!("Riflo"))
            .ok()
            .filter(|hwnd| hwnd.0 != std::ptr::null_mut())
        else {
            return;
        };
        let mut pid = 0;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        if pid != std::process::id() {
            return;
        }
        let _ = ShowWindow(hwnd, SW_SHOW);
        if IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_RESTORE);
        }
        let _ = BringWindowToTop(hwnd);
        let _ = SetForegroundWindow(hwnd);
    }
}

#[cfg(not(target_os = "windows"))]
fn reveal_main_window_for_approval() {}

async fn wait_for_host_approval(state: &Arc<SpikeState>, candidate: &riflo_net::RifloConnection) -> bool {
    let peer = candidate.remote_peer();
    if riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes())
        .is_ok_and(|key| state.trusted.allows_without_approval(&key))
    {
        return true;
    }
    let approval_id = state.next_approval_id.fetch_add(1, Ordering::Relaxed);
    let (tx, rx) = tokio::sync::oneshot::channel();
    state
        .approval_waiters
        .lock()
        .expect("approval-waiters")
        .insert(approval_id, tx);
    let peer_id_hex = peer_debug_hex(&peer);
    let name = state
        .trusted
        .records()
        .ok()
        .and_then(|records| {
            records.into_iter().find_map(|record| {
                (record.public_key.as_bytes() == peer.as_bytes()).then_some(record.metadata.name)
            })
        })
        .unwrap_or_default();
    state
        .approval_requests
        .lock()
        .expect("approval-requests")
        .insert(approval_id, (peer_id_hex.clone(), name.clone()));
    reveal_main_window_for_approval();
    let _ = state.host_events.send(HostEvent {
        kind: "approval_request",
        peer_id_hex,
        name,
        text: String::new(),
        approval_id,
    });
    let approved = tokio::select! {
        _ = candidate.wait_closed() => false,
        decision = tokio::time::timeout(APPROVAL_TIMEOUT, rx) => matches!(decision, Ok(Ok(true))),
    };
    state
        .approval_waiters
        .lock()
        .expect("approval-waiters")
        .remove(&approval_id);
    state
        .approval_requests
        .lock()
        .expect("approval-requests")
        .remove(&approval_id);
    let _ = state.host_events.send(HostEvent {
        kind: "approval_closed",
        peer_id_hex: String::new(),
        name: String::new(),
        text: String::new(),
        approval_id,
    });
    approved
}

/// Yerel cihaz ve host durumu — ThisDevice ekrani bunu poll/stream ile tazeler.
pub fn local_device_info() -> anyhow::Result<LocalDeviceDto> {
    let state = require_state()?;
    let pairing_status = pin_status_text(state.pairing.pin_status()).to_string();
    let pin = if pairing_status == "valid" {
        state
            .pairing_pin
            .lock()
            .expect("pairing-pin")
            .clone()
            .unwrap_or_default()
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
    let mut records = state
        .trusted
        .records()
        .map_err(|e| anyhow::anyhow!("trust records: {e}"))?;
    records.sort_by_key(|record| record.public_key.to_hex());
    Ok(records
        .into_iter()
        .map(|record| TrustedPeerDto {
            peer_id_hex: record.public_key.to_hex(),
            name: record.metadata.name,
            paired_at_unix: record.metadata.paired_at as i64,
            last_used_unix: record.metadata.last_used as i64,
            revoked: record.metadata.revoked,
            allows_without_approval: record.metadata.allow_without_approval && !record.metadata.revoked,
        })
        .collect())
}

pub fn set_peer_unattended(peer_hex: String, enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    let peer: riflo_net::PeerId = peer_hex.parse()?;
    let key = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes())?;
    anyhow::ensure!(
        state.trusted.set_allow_without_approval(&key, enabled)?,
        "Device is not trusted"
    );
    Ok(())
}

/// Trust kaydini siler ve o peer'in iki yonlu acik oturumlarini kapatir.
pub async fn revoke_trusted_peer(peer_hex: String) -> anyhow::Result<bool> {
    let state = require_state()?;
    let peer_id: riflo_net::PeerId = peer_hex
        .trim()
        .parse()
        .map_err(|e| anyhow::anyhow!("gecersiz peer id: {e}"))?;
    let key = riflo_crypto::DevicePublicKey::from_bytes(peer_id.as_bytes())
        .map_err(|e| anyhow::anyhow!("gecersiz peer key: {e}"))?;
    let removed = state
        .trusted
        .revoke(&key)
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
    close_pending_approvals(&state, Some(peer_id));
    let _ = state.host_events.send(HostEvent {
        kind: "trust_changed",
        peer_id_hex: peer_hex,
        name: String::new(),
        text: String::new(),
        approval_id: 0,
    });
    Ok(removed)
}

fn emit_host_event(state: &SpikeState, kind: &'static str, peer: riflo_net::PeerId) {
    let peer_id_hex = peer_debug_hex(&peer);
    let name = state
        .trusted
        .records()
        .ok()
        .and_then(|records| {
            records.into_iter().find_map(|record| {
                (record.public_key.as_bytes() == peer.as_bytes()).then_some(record.metadata.name)
            })
        })
        .unwrap_or_default();
    let _ = state.host_events.send(HostEvent {
        kind,
        peer_id_hex,
        name,
        text: String::new(),
        approval_id: 0,
    });
}

/// Host tarafinda uzak client'tan gelen sohbet mesaji — apple HostService
/// receiveChat parity'si. kind="chat" host event'i olarak yayilir; dart tarafi
/// host sohbet panelini besler.
fn emit_host_chat(state: &SpikeState, peer: riflo_net::PeerId, text: String) {
    let peer_id_hex = peer_debug_hex(&peer);
    let name = state
        .trusted
        .records()
        .ok()
        .and_then(|records| {
            records.into_iter().find_map(|record| {
                (record.public_key.as_bytes() == peer.as_bytes()).then_some(record.metadata.name)
            })
        })
        .unwrap_or_default();
    let _ = state.host_events.send(HostEvent {
        kind: "chat",
        peer_id_hex,
        name,
        text,
        approval_id: 0,
    });
}

/// Inbound pairing/session degisimleri — shell trust listesini ve host kartini tazeler.
pub fn watch_host_events(sink: StreamSink<HostEventDto>) {
    let Ok(state) = require_state() else { return };
    let mut rx = state.host_events.subscribe();
    spike_runtime().spawn(async move {
        // Subscription öncesi gelen istekleri replay et. Broadcast yalnızca gelecek
        // event'leri taşır; persist-sharing bootstrap'ında accept loop UI abonesinden
        // önce aktif olabilir. Dart tarafı aynı id'yi dedupe eder.
        let pending: Vec<(u32, String, String)> = state
            .approval_requests
            .lock()
            .expect("approval-requests")
            .iter()
            .map(|(id, (peer, name))| (*id, peer.clone(), name.clone()))
            .collect();
        for (approval_id, peer_id_hex, name) in pending {
            if sink
                .add(HostEventDto {
                    kind: "approval_request".to_string(),
                    peer_id_hex,
                    name,
                    text: String::new(),
                    approval_id,
                })
                .is_err()
            {
                return;
            }
        }
        loop {
            match tokio::time::timeout(HOST_STREAM_LIVENESS_INTERVAL, rx.recv()).await {
                Ok(Ok(event)) => {
                    if sink
                        .add(HostEventDto {
                            kind: event.kind.to_string(),
                            peer_id_hex: event.peer_id_hex,
                            name: event.name,
                            text: event.text,
                            approval_id: event.approval_id,
                        })
                        .is_err()
                    {
                        break;
                    }
                }
                Ok(Err(tokio::sync::broadcast::error::RecvError::Lagged(_))) => continue,
                Ok(Err(tokio::sync::broadcast::error::RecvError::Closed)) => break,
                Err(_) => {
                    // HostEvent stream'inde Dart tarafi kind filtresi yok; bu
                    // keepalive ucuz bir trust/local-info tazelemesi uretir.
                    // Veri kalitesi degismez; mesaj yalniz FRB cancellation'in
                    // uyandirilmasi ve task'in kapali portu gormesi icindir.
                    if sink
                        .add(HostEventDto {
                            kind: "keepalive".to_string(),
                            peer_id_hex: local_peer_hex_or_empty(),
                            name: String::new(),
                            text: String::new(),
                            approval_id: 0,
                        })
                        .is_err()
                    {
                        break;
                    }
                }
            }
        }
    });
}

fn spawn_inbound_host_session(connection: riflo_net::RifloConnection, state: Arc<SpikeState>) {
    let peer = connection.remote_peer();
    let device_name = state.device_name.lock().expect("device-name").clone();
    spike_runtime().spawn(async move {
        if !state.host_enabled.load(Ordering::Relaxed) {
            connection.close(6, b"remote access disabled");
            return;
        }
        // Require-approval trusted peer için bile geçerlidir (legacy winapp/macOS
        // parity). Timeout/Hayır sessiz kabul değil auth-failure close'dur.
        if !wait_for_host_approval(&state, &connection).await {
            connection.close(riflo_net::CLOSE_CODE_APPROVAL_REQUIRED, b"approval not granted");
            return;
        }
        if !state.host_enabled.load(Ordering::Relaxed) {
            connection.close(6, b"remote access disabled");
            return;
        }
        if !riflo_net::TrustPolicy::is_trusted(state.trusted.as_ref(), &peer) {
            connection.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
            return;
        }
        // Windows'ta gercek DXGI/MFT host medya motoru; diger platformlarda host_media
        // transport-only fallback uretir ve mevcut macOS derleme/davranisi korunur.
        let hooks = state.host_media.session_hooks();
        let session = riflo_net::HostSession::new(
            connection,
            hooks.encoder,
            hooks.input,
            hooks.clipboard,
            1100,
            hooks.monitor,
            &device_name,
        )
        .await;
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
        // Uzak client chat gonderirse host event bus'a yayilir — dart tarafi
        // host sohbet panelini besler (apple HostService receiveChat parity'si).
        {
            let chat_state = Arc::clone(&state);
            session.set_chat_callback(Box::new(move |text| {
                emit_host_chat(&chat_state, peer, text);
            }));
        }
        state
            .host_sessions
            .lock()
            .expect("host-sessions")
            .push(Arc::clone(&session));
        sync_host_presence(&state);
        let media_stop = state.host_media.register_session(&session);
        emit_host_event(&state, "session_started", peer);
        while !session.connection().is_closed() {
            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        }
        session.shutdown();
        media_stop.store(true, Ordering::Relaxed);
        state
            .host_sessions
            .lock()
            .expect("host-sessions")
            .retain(|item| !Arc::ptr_eq(item, &session));
        sync_host_presence(&state);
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
            let is_trusted = trusted_key
                .as_ref()
                .is_some_and(|key| state.trusted.contains(key));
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
                )
                .await;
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
                            )
                            .await
                            .unwrap_or(false);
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
                )
                .await
                .unwrap_or(false);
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
/// Windows'ta ilk acilista paylasilan capture/encode/audio pipeline'i da kurulur;
/// diger platformlarda host_media no-op fallback'tir.
pub async fn set_sharing_enabled(enabled: bool) -> anyhow::Result<()> {
    let state = require_state()?;
    if enabled {
        if state.host_enabled.load(Ordering::Relaxed) {
            return Ok(());
        }
        let ports = state
            .endpoint
            .socket_ports()
            .ok_or_else(|| anyhow::anyhow!("endpoint socket portu yok"))?;
        let device_name = state.device_name.lock().expect("device-name").clone();
        let advertiser = riflo_net::MdnsAdvertiser::start(
            state.endpoint.local_peer(),
            ports,
            &device_name,
            None,
        )
        .map_err(|e| anyhow::anyhow!("mdns advertise: {e}"))?;
        *state.advertiser.lock().expect("advertiser") = Some(advertiser);
        state.host_enabled.store(true, Ordering::Relaxed);
        state.host_media.ensure_started();
        ensure_host_accept_loop(&state);
        if let Err(err) = persist_host_bool(&state, "sharing_enabled", true) {
            dbglog(&format!("settings: sharing_enabled kaydedilemedi: {err}"));
        }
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
    close_pending_approvals(&state, None);
    sync_host_presence(&state);
    if let Err(err) = persist_host_bool(&state, "sharing_enabled", false) {
        dbglog(&format!("settings: sharing_enabled kaydedilemedi: {err}"));
    }
    dbglog("host: sharing kapandi");
    Ok(())
}

/// Inbound pairing icin tek kullanimlik 6 haneli kod uretir (2 dk TTL).
pub fn begin_pairing() -> anyhow::Result<String> {
    let state = require_state()?;
    if !state.host_enabled.load(Ordering::Relaxed) {
        return Err(anyhow::anyhow!("uzaktan erisim kapali"));
    }
    let pin = state
        .pairing
        .arm(120)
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
    let pin = state
        .pairing_pin
        .lock()
        .expect("pairing-pin")
        .clone()
        .ok_or_else(|| anyhow::anyhow!("aktif pairing kodu yok"))?;
    Ok(format!(
        "riflo://pair?v=1&id={}&pin={}",
        peer_debug_hex(&state.endpoint.local_peer()),
        pin
    ))
}

/// Host tarafindan tum canli inbound oturumlara sohbet mesaji fan-out'u —
/// apple HostService chat.send parity'si (`for target in targets sendChat`).
/// Hic aktif oturum yoksa hata doner; dart tarafi mesaji failed isaretler
/// (sessiz kayip yok sozlesmesi).
pub async fn host_send_chat(text: String) -> anyhow::Result<()> {
    let state = require_state()?;
    let sessions: Vec<Arc<riflo_net::HostSession>> = state
        .host_sessions
        .lock()
        .expect("host-sessions")
        .iter()
        .filter(|session| !session.connection().is_closed())
        .cloned()
        .collect();
    if sessions.is_empty() {
        return Err(anyhow::anyhow!("aktif istemci oturumu yok"));
    }
    let mut first_error: Option<anyhow::Error> = None;
    for session in &sessions {
        if let Err(error) = session.send_chat(text.clone()).await {
            first_error.get_or_insert_with(|| anyhow::anyhow!("chat: {error}"));
        }
    }
    match first_error {
        Some(error) => Err(error),
        None => Ok(()),
    }
}

/// Host tarafindaki tum inbound istemci oturumlarini kapatir — aktif
/// paylasim banner'indaki "Tum baglantilari kes" aksiyonu. Shutdown
/// idempotent'tir; kapanan baglantilarin ayiklanmasi host-event loop'unun
/// normal `active_host_session_count` akisiyla devam eder.
pub fn terminate_all_host_sessions() {
    if let Ok(state) = require_state() {
        let sessions: Vec<Arc<riflo_net::HostSession>> = state
            .host_sessions
            .lock()
            .expect("host-sessions")
            .iter()
            .cloned()
            .collect();
        for session in sessions {
            session.shutdown();
        }
    }
}

// ============================================================================
// FAZ 4-d — file transfer / reconnect observability / WoL (additive)
// crates/riflo-net degistirilmedi; kopruye ozgu eksikler burada ayrilmistir.
// ============================================================================

fn connect_error_slot() -> &'static StdMutex<Option<String>> {
    use std::sync::OnceLock;
    static SLOT: OnceLock<StdMutex<Option<String>>> = OnceLock::new();
    SLOT.get_or_init(|| StdMutex::new(None))
}

/// Son connect_device bootstrap hatasi — FRB stream API'si async setup hatasini
/// Dart stream error'i olarak tasimadigi icin reconnect siniflandirmasi bunu pollar.
pub fn session_connect_error() -> String {
    connect_error_slot()
        .lock()
        .expect("connect-error")
        .clone()
        .unwrap_or_default()
}

struct ClientMicState {
    stop: Arc<AtomicBool>,
}

fn client_mic_slot() -> &'static StdMutex<Option<ClientMicState>> {
    use std::sync::OnceLock;
    static SLOT: OnceLock<StdMutex<Option<ClientMicState>>> = OnceLock::new();
    SLOT.get_or_init(|| StdMutex::new(None))
}

/// Client mikrofon yakalamayi acar/kapatir. Windows'ta WASAPI capture endpoint'i
/// okunur ve wire PCM frame'leri aktif ClientSession'a gonderilir; diger
/// platformlarda desteklenmedigi icin false doner. Toggle idempotent'tir.
pub fn set_microphone_enabled(enabled: bool) -> bool {
    if !enabled {
        if let Some(state) = client_mic_slot().lock().expect("client-mic").take() {
            state.stop.store(true, Ordering::Relaxed);
        }
        return true;
    }

    #[cfg(target_os = "windows")]
    {
        // Enable cagrisi yeni/aktif ClientSession'a baglanmali; reconnect
        // yarisi eski capture'i kisa sure canli tutarsa once onu durdururuz.
        if let Some(state) = client_mic_slot().lock().expect("client-mic").take() {
            state.stop.store(true, Ordering::Relaxed);
        }
        let session = match session_slot().lock().expect("l").clone() {
            Some(session) => session,
            None => return false,
        };
        let stop = Arc::new(AtomicBool::new(false));
        let stop_thread = Arc::clone(&stop);
        *client_mic_slot().lock().expect("client-mic") = Some(ClientMicState {
            stop: Arc::clone(&stop),
        });
        // WASAPI capture nesnesi COM apartment/thread affinity tasiyabilir;
        // host sistem-sesi fanout'uyla ayni nedenle capture thread icinde kurulur.
        // Kurulum sonucu kisa bir el-sikismayla geri okunur — basarisiz mic'i
        // UI "acik" gostermez.
        let (ready_tx, ready_rx) = std::sync::mpsc::channel::<bool>();
        let spawn = std::thread::Builder::new()
            .name("riflo-client-mic".to_string())
            .spawn(move || {
                let capture = match riflo_host_win::WasapiMicCapture::new() {
                    Ok(capture) => {
                        let _ = ready_tx.send(true);
                        capture
                    }
                    Err(_) => {
                        let _ = ready_tx.send(false);
                        return;
                    }
                };
                while !stop_thread.load(Ordering::Relaxed) && !session.connection().is_closed() {
                    match capture.read_pending() {
                        Ok(pcm) if !pcm.is_empty() => {
                            let _ = session.send_audio_pcm(&pcm);
                            std::thread::sleep(std::time::Duration::from_millis(5));
                        }
                        Ok(_) => std::thread::sleep(std::time::Duration::from_millis(10)),
                        Err(_) => std::thread::sleep(std::time::Duration::from_millis(80)),
                    }
                }
            });
        if spawn.is_err() {
            *client_mic_slot().lock().expect("client-mic") = None;
            return false;
        }
        match ready_rx.recv_timeout(std::time::Duration::from_millis(500)) {
            Ok(true) => return true,
            _ => {
                stop.store(true, Ordering::Relaxed);
                *client_mic_slot().lock().expect("client-mic") = None;
                return false;
            }
        }
    }

    #[cfg(not(target_os = "windows"))]
    {
        false
    }
}

/// Aktif session ack'i alinmis ve connection acik mi.
pub fn session_is_active() -> bool {
    session_slot()
        .lock()
        .expect("l")
        .as_ref()
        .is_some_and(|session| !session.connection().is_closed())
}

/// Aktif session slot'u varsa QUIC close durumu; slot yoksa true.
pub fn session_is_closed() -> bool {
    session_slot()
        .lock()
        .expect("l")
        .as_ref()
        .is_none_or(|session| session.connection().is_closed())
}

fn pending_file_offers() -> &'static StdMutex<HashMap<u32, riflo_net::IncomingOffer>> {
    use std::sync::OnceLock;
    static OFFERS: OnceLock<StdMutex<HashMap<u32, riflo_net::IncomingOffer>>> = OnceLock::new();
    OFFERS.get_or_init(|| StdMutex::new(HashMap::new()))
}

/// Gelen FileTransfer stream'lerini session connection'inda kabul eder.
/// Pending teklifler transfer id bazli map'te tutulur — apple UI'indaki tek-slot
/// teklif ezme bug'i burada yapisal olarak yok.
fn setup_file_receiver(connection: &riflo_net::RifloConnection) {
    pending_file_offers().lock().expect("file-offers").clear();
    let offer_callback: riflo_net::OfferCallback = Arc::new(move |offer| {
        let transfer_id = offer.transfer_id;
        let name = offer.name.clone();
        let size = offer.size;
        pending_file_offers()
            .lock()
            .expect("file-offers")
            .insert(transfer_id, offer);
        emit_session_event(SessionEventDto::file_offer(transfer_id, name, size));
    });
    let progress_callback: riflo_net::RecvProgressCallback =
        Arc::new(move |transfer_id, done, total, status| {
            emit_session_event(SessionEventDto::file_recv_progress(
                transfer_id,
                done,
                total,
                status,
            ));
        });
    let connection = connection.clone();
    spike_runtime().spawn(async move {
        riflo_net::file_accept_loop(connection, offer_callback, progress_callback).await;
    });
}

/// Gelen teklifi kullanicinin sectigi hedefe kabul eder.
pub async fn session_file_accept(transfer_id: u32, dest_path: String) -> anyhow::Result<()> {
    let offer = pending_file_offers()
        .lock()
        .expect("file-offers")
        .remove(&transfer_id)
        .ok_or_else(|| anyhow::anyhow!("bekleyen dosya teklifi yok: {transfer_id}"))?;
    if offer.accept(PathBuf::from(dest_path)).await {
        Ok(())
    } else {
        Err(anyhow::anyhow!("dosya teklifi artik gecerli degil"))
    }
}

/// Gelen teklifi reddeder — Reject wire mesaji gonderene geri yayilir.
pub async fn session_file_reject(transfer_id: u32) -> anyhow::Result<()> {
    let offer = pending_file_offers()
        .lock()
        .expect("file-offers")
        .remove(&transfer_id)
        .ok_or_else(|| anyhow::anyhow!("bekleyen dosya teklifi yok: {transfer_id}"))?;
    if offer.reject().await {
        Ok(())
    } else {
        Err(anyhow::anyhow!("dosya teklifi artik gecerli degil"))
    }
}

enum BridgeSendFailure {
    Rejected,
    Failed(anyhow::Error),
}

type BridgeSendResult<T> = std::result::Result<T, BridgeSendFailure>;

impl From<riflo_net::NetError> for BridgeSendFailure {
    fn from(error: riflo_net::NetError) -> Self {
        Self::Failed(anyhow::anyhow!(error))
    }
}
impl From<riflo_protocol::ProtocolError> for BridgeSendFailure {
    fn from(error: riflo_protocol::ProtocolError) -> Self {
        Self::Failed(anyhow::anyhow!(error))
    }
}
impl From<std::io::Error> for BridgeSendFailure {
    fn from(error: std::io::Error) -> Self {
        Self::Failed(anyhow::anyhow!(error))
    }
}

fn encode_bridge_file_message(
    message: &riflo_protocol::file_transfer::FileTransferMessage,
) -> BridgeSendResult<Vec<u8>> {
    let mut payload = bytes::BytesMut::new();
    riflo_protocol::file_transfer::encode_file_message(message, &mut payload)?;
    Ok(payload.to_vec())
}

async fn write_bridge_file_message(
    send: &mut iroh::endpoint::SendStream,
    message: &riflo_protocol::file_transfer::FileTransferMessage,
) -> BridgeSendResult<()> {
    let payload = encode_bridge_file_message(message)?;
    riflo_net::write_frame(send, message.message_type(), 0, &payload).await?;
    Ok(())
}

async fn read_bridge_file_message(
    recv: &mut iroh::endpoint::RecvStream,
) -> BridgeSendResult<riflo_protocol::file_transfer::FileTransferMessage> {
    let mut scratch = Vec::new();
    let header = riflo_net::read_frame_into(recv, &mut scratch).await?;
    Ok(riflo_protocol::file_transfer::decode_file_message(
        header.message_type,
        &scratch[..header.payload_len],
    )?)
}

/// riflo_net::send_file'in typed-reject donemeyen API'sini degistirmeden kopru
/// tarafinda protocol-semantik gonderici. Reject response'u network failure'dan
/// ayirir; chunk offset/hash/resume davranisi core implementasyonla birebir.
async fn bridge_send_file(
    connection: &riflo_net::RifloConnection,
    path: &std::path::Path,
    directory: Option<&str>,
    transfer_id: u32,
    rate_limit_bytes_per_sec: u64,
) -> BridgeSendResult<u64> {
    use riflo_protocol::file_transfer::FileTransferMessage;
    use sha2::Digest;
    use tokio::io::{AsyncReadExt, AsyncSeekExt};

    const CHUNK: usize = 128 * 1024;
    let metadata = tokio::fs::metadata(path).await?;
    let size = metadata.len();
    let name = path
        .file_name()
        .and_then(|item| item.to_str())
        .ok_or_else(|| BridgeSendFailure::Failed(anyhow::anyhow!("invalid file name")))?
        .to_string();
    let (mut send, mut recv) = connection
        .open_bi_stream(riflo_protocol::StreamKind::FileTransfer)
        .await?;
    let opening = if let Some(directory) = directory {
        FileTransferMessage::Place {
            transfer_id,
            directory: directory.to_string(),
            name,
            size,
        }
    } else {
        FileTransferMessage::Offer {
            transfer_id,
            name,
            size,
        }
    };
    write_bridge_file_message(&mut send, &opening).await?;
    let response = tokio::time::timeout(
        std::time::Duration::from_secs(130),
        read_bridge_file_message(&mut recv),
    )
    .await
    .map_err(|_| BridgeSendFailure::Failed(anyhow::anyhow!("file transfer response timeout")))??;
    let resume_offset = match response {
        FileTransferMessage::Accept {
            transfer_id: id,
            resume_offset,
        } if id == transfer_id => resume_offset,
        FileTransferMessage::Reject { .. } => return Err(BridgeSendFailure::Rejected),
        _ => {
            return Err(BridgeSendFailure::Failed(anyhow::anyhow!(
                "unexpected file transfer response"
            )));
        }
    };

    let mut file = tokio::fs::File::open(path).await?;
    if resume_offset > 0 {
        file.seek(std::io::SeekFrom::Start(resume_offset)).await?;
    }
    let mut hasher = sha2::Sha256::new();
    if resume_offset > 0 {
        let mut skip_file = tokio::fs::File::open(path).await?;
        let mut remaining = resume_offset;
        let mut buf = vec![0_u8; CHUNK];
        while remaining > 0 {
            let take = remaining.min(CHUNK as u64) as usize;
            let read = skip_file.read(&mut buf[..take]).await?;
            if read == 0 {
                break;
            }
            hasher.update(&buf[..read]);
            remaining -= read as u64;
        }
    }

    let started = tokio::time::Instant::now();
    let mut offset = resume_offset;
    let mut buf = vec![0_u8; CHUNK];
    loop {
        let read = file.read(&mut buf).await?;
        if read == 0 {
            break;
        }
        hasher.update(&buf[..read]);
        write_bridge_file_message(
            &mut send,
            &FileTransferMessage::Chunk {
                transfer_id,
                offset,
                data: buf[..read].to_vec(),
            },
        )
        .await?;
        offset += read as u64;
        emit_session_event(SessionEventDto::file_send_progress(
            transfer_id,
            offset,
            size,
        ));
        let elapsed = started.elapsed().as_secs_f64();
        if elapsed > 0.0 && rate_limit_bytes_per_sec > 0 {
            let expected = (offset - resume_offset) as f64 / rate_limit_bytes_per_sec as f64;
            if expected > elapsed {
                let deficit = expected - elapsed;
                if deficit > 0.005 {
                    tokio::time::sleep(std::time::Duration::from_secs_f64(deficit.min(0.25))).await;
                }
            }
        }
    }
    let digest: [u8; 32] = hasher.finalize().into();
    write_bridge_file_message(
        &mut send,
        &FileTransferMessage::Done {
            transfer_id,
            sha256: digest,
        },
    )
    .await?;
    let _ = send.finish();
    tokio::time::sleep(std::time::Duration::from_millis(150)).await;
    Ok(offset - resume_offset)
}

fn spawn_bridge_file_send(path: String, directory: Option<String>) -> anyhow::Result<u32> {
    let session = require_session()?;
    let pathbuf = PathBuf::from(&path);
    let total = std::fs::metadata(&pathbuf)
        .map_err(|error| anyhow::anyhow!("dosya okunamadi: {error}"))?
        .len();
    static NEXT_ID: AtomicU32 = AtomicU32::new(1);
    let transfer_id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let connection = session.connection().clone();
    spike_runtime().spawn(async move {
        let result = bridge_send_file(
            &connection,
            &pathbuf,
            directory.as_deref(),
            transfer_id,
            riflo_net::DEFAULT_RATE_LIMIT_BYTES_PER_SEC,
        )
        .await;
        let status = match &result {
            Ok(_) => 0,
            Err(BridgeSendFailure::Rejected) => -4,
            Err(BridgeSendFailure::Failed(error)) => {
                dbglog(&format!("file send {transfer_id} hata: {error}"));
                -3
            }
        };
        emit_session_event(SessionEventDto::file_send_done(transfer_id, total, status));
    });
    Ok(transfer_id)
}

/// Dosya gonder — alicidan acik accept/reject ister. transfer id hemen doner;
/// progress/completion file_send_* event'leriyle akar.
pub fn session_send_file(path: String) -> anyhow::Result<u32> {
    spawn_bridge_file_send(path, None)
}

/// Dosyayi uzak browser'daki secili klasore yukler (Place; alici onay sormaz).
pub fn session_send_file_into(path: String, directory: String) -> anyhow::Result<u32> {
    spawn_bridge_file_send(path, Some(directory))
}

pub struct DirEntryDto {
    pub name: String,
    pub is_dir: bool,
    pub size: u64,
}

pub struct DirectoryListingDto {
    pub path: String,
    pub entries: Vec<DirEntryDto>,
}

/// Uzak klasoru listeler — FileBrowser navigation stack'inin tek veri kaynagi.
pub async fn session_list_directory(path: String) -> anyhow::Result<DirectoryListingDto> {
    let session = require_session()?;
    let (path, entries) = riflo_net::request_directory(session.connection(), &path)
        .await
        .map_err(|error| anyhow::anyhow!("klasor acilamadi: {error}"))?;
    Ok(DirectoryListingDto {
        path,
        entries: entries
            .into_iter()
            .map(|entry| DirEntryDto {
                name: entry.name,
                is_dir: entry.is_dir,
                size: entry.size,
            })
            .collect(),
    })
}

/// Uzak dosyayi indirme talebi — host dosyayi ayri bir offer olarak geri gonderir.
pub async fn session_pull_file(path: String) -> anyhow::Result<()> {
    let session = require_session()?;
    riflo_net::request_pull(session.connection(), &path)
        .await
        .map_err(|error| anyhow::anyhow!("dosya cekilemedi: {error}"))
}

// --- WoL cache + gonderim ---

fn wol_cache_path() -> PathBuf {
    app_data_dir().join("wol-cache.txt")
}

fn read_wol_cache() -> HashMap<String, (String, String)> {
    let mut result = HashMap::new();
    let Ok(text) = std::fs::read_to_string(wol_cache_path()) else {
        return result;
    };
    for line in text.lines() {
        let mut parts = line.split_whitespace();
        if let (Some(peer), Some(mac), Some(ip)) = (parts.next(), parts.next(), parts.next()) {
            result.insert(peer.to_string(), (mac.to_string(), ip.to_string()));
        }
    }
    result
}

fn write_wol_cache(cache: &HashMap<String, (String, String)>) {
    if let Some(parent) = wol_cache_path().parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let mut rows = cache.iter().collect::<Vec<_>>();
    rows.sort_by_key(|(peer, _)| (*peer).clone());
    let text = rows
        .into_iter()
        .map(|(peer, (mac, ip))| format!("{peer} {mac} {ip}\n"))
        .collect::<String>();
    let _ = std::fs::write(wol_cache_path(), text);
}

fn first_ipv4(addrs: &[String]) -> Option<String> {
    addrs.iter().find_map(|addr| {
        let host = addr
            .rsplit_once(':')
            .map(|(host, _)| host)
            .unwrap_or(addr.as_str());
        (!host.contains(']') && host.parse::<std::net::Ipv4Addr>().is_ok())
            .then(|| host.to_string())
    })
}

fn remember_wol_candidate(peer_hex: &str, mac_hex: &str, addrs: &[String]) {
    if mac_hex.len() != 12 {
        return;
    }
    let Some(ip) = first_ipv4(addrs) else {
        return;
    };
    let mut cache = read_wol_cache();
    cache.insert(peer_hex.to_string(), (mac_hex.to_string(), ip));
    write_wol_cache(&cache);
}

fn parse_mac_hex(mac_hex: &str) -> anyhow::Result<[u8; 6]> {
    let compact: String = mac_hex.chars().filter(|c| *c != ':' && *c != '-').collect();
    if compact.len() != 12 {
        return Err(anyhow::anyhow!("gecersiz MAC adresi"));
    }
    let mut mac = [0_u8; 6];
    for (index, byte) in mac.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&compact[index * 2..index * 2 + 2], 16)
            .map_err(|_| anyhow::anyhow!("gecersiz MAC adresi"))?;
    }
    Ok(mac)
}

/// SECURITY.md §12: yalnizca LAN subnet directed broadcast. MAC/ip cifti cihaz
/// cevrimiciyken cache'lenir; offline trusted kart restart sonrasi da uyandirilabilir.
/// shortcut: son octet .255 (/24 varsayimi), netmask iface API'si eklenince upgrade.
pub async fn wake_device(peer_hex: String) -> anyhow::Result<()> {
    let cache = read_wol_cache();
    let (mac_hex, ip_text) = cache
        .get(&peer_hex)
        .ok_or_else(|| anyhow::anyhow!("bu cihaz icin WoL MAC kaydi yok"))?;
    let mac = parse_mac_hex(mac_hex)?;
    let ip: std::net::Ipv4Addr = ip_text
        .parse()
        .map_err(|_| anyhow::anyhow!("gecersiz LAN adresi"))?;
    if !ip.is_private() {
        return Err(anyhow::anyhow!(
            "WoL yalnizca ozel LAN adresleri icin kullanilabilir"
        ));
    }
    let mut octets = ip.octets();
    octets[3] = 255;
    let broadcast = std::net::SocketAddr::new(
        std::net::IpAddr::V4(std::net::Ipv4Addr::from(octets)),
        riflo_net::WOL_DEFAULT_PORT,
    );
    riflo_net::send_wake_on_lan(&mac, broadcast)
        .await
        .map_err(|error| anyhow::anyhow!("wol gonderilemedi: {error}"))
}

/// Offline kartta Wake butonu gorunurlugu icin cache sorgusu.
pub fn can_wake_device(peer_hex: String) -> bool {
    read_wol_cache().contains_key(&peer_hex)
}

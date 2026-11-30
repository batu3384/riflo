use std::ffi::{CStr, c_char};
use std::net::{IpAddr, SocketAddr};
use std::ptr;
use std::sync::{Arc, Condvar, Mutex, OnceLock, RwLock};

use riflo_core::ReassemblerConfig;
use riflo_crypto::{DeviceIdentity, TrustedPeers};
use riflo_net::{
    ClientSession, DatagramDispatcher, DiscoveredPeer, EncoderControl, EndpointConfig, HostSession,
    MdnsAdvertiser, MdnsBrowser, MdnsPorts, NetworkMode, PeerId, RifloEndpoint, TrustPolicy,
};
use riflo_protocol::InputMessage;
use tokio::runtime::Runtime;
use tokio::sync::{Semaphore, mpsc, watch};

/// `eprintln!` kapalı stderr'da panic eder; teşhis logu write hatasını yutar.
macro_rules! log_line {
    ($($arg:tt)*) => {{
        use std::io::Write as _;
        let _ = ::std::writeln!(::std::io::stderr().lock(), $($arg)*);
    }};
}

// 60fps burst'lerde ~600-1800 fragment/sn — 256 kapasite ~0.25sn tampon, consumer
// jitter'inda try_send drop'lari fragment (ve dolayisiyla tum frame) kaybi uretiyordu
const VIDEO_CHANNEL_CAPACITY: usize = 1024;

/// SECURITY.md §7: kullanıcı yalnızca yerel ağdan bağlantıya izin verebilir —
/// LanOnly relay/holepunching'i kapatır, yalnızca doğrudan LAN path'i kalır.
/// Endpoint create edilmeden önce ayarlanmalı; sonradan değişiklik yeni endpoint'lere uygulanır.
static NETWORK_MODE_LAN_ONLY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Self-host relay: RIFLO_RELAY_URL ortam değişkeni (örn. https://relay.example.com).
/// Boşsa n0 public relay ağı. İki tarafın da aynı relay'i kullanması gerekir.
fn relay_url() -> Option<String> {
    std::env::var("RIFLO_RELAY_URL").ok().filter(|v| !v.is_empty())
}

fn network_mode() -> NetworkMode {
    if NETWORK_MODE_LAN_ONLY.load(std::sync::atomic::Ordering::Acquire) {
        NetworkMode::LanOnly
    } else {
        NetworkMode::Internet
    }
}
const AUDIO_CHANNEL_CAPACITY: usize = 64;

fn runtime() -> &'static Runtime {
    static RUNTIME: OnceLock<Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        Runtime::new().unwrap_or_else(|err| panic!("tokio runtime creation failed: {err}"))
    })
}

/// Runtime icinden (or. session callback'i icinden) cagrilinca reentrant panic
/// olmamasi icin block_in_place kullanir; disaridan cagri dogrudan block_on.
/// multi-thread runtime'da block_in_place guvenli.
fn block_on_anywhere<F: std::future::Future>(fut: F) -> F::Output {
    if tokio::runtime::Handle::try_current().is_ok() {
        tokio::task::block_in_place(|| runtime().block_on(fut))
    } else {
        runtime().block_on(fut)
    }
}

#[unsafe(no_mangle)]
/// SECURITY.md §7 politika kontrolü: nonzero = yalnızca yerel ağ, 0 = internet (relay dahil).
/// Host/client create'ten ÖNCE çağrılmalı.
pub extern "C" fn riflo_set_lan_only(lan_only: i32) {
    NETWORK_MODE_LAN_ONLY.store(lan_only != 0, std::sync::atomic::Ordering::Release);
}

#[unsafe(no_mangle)]
pub extern "C" fn riflo_init() -> i32 {
    // iOS'ta tek secure store "protected data" — keyring v1 default'u macOS legacy
    // keychain'idir ve iOS'ta store register edilmez; burada açıkça kurulur.
    // macOS davranışı değişmez: legacy keychain zaten default feature ile aktif.
    #[cfg(target_os = "ios")]
    {
        use std::sync::Once;
        static REGISTER: Once = Once::new();
        REGISTER.call_once(|| {
            match apple_native_keyring_store::protected::Store::new() {
                Ok(store) => {
                    keyring_core::set_default_store(store);
                    log_line!("riflo-ffi: ios keyring store registered");
                }
                Err(err) => log_line!("riflo-ffi: protected store creation failed: {err}"),
            }
        });
    }
    let _ = runtime();
    0
}

/// Peer başına aktif bağlantı kaydı — revoke sonrası açık oturumun
/// sonlandırılması için (SECURITY.md §6). Clone'lar aynı QUIC bağlantısını
/// paylaşır; close idempotent olduğundan bayat kayıtlar zararsızdır.
type ActiveConnections = Arc<Mutex<std::collections::HashMap<[u8; 32], riflo_net::RifloConnection>>>;

/// SECURITY.md §7: bağlantı onay politikası.
/// AutoAccept — trusted peer otomatik kabul (varsayılan, mevcut davranış)
/// RequireApproval — her bağlantıda kullanıcı onayı istenir
#[derive(Clone, Copy, PartialEq, Eq)]
enum AcceptPolicy {
    AutoAccept,
    RequireApproval,
}

/// Bekleyen onay isteği — accept loop oneshot ile yanıtı bekler,
/// UI tarafı resolve export'uyla karar verir.
type ApprovalCallbackFfi = extern "C" fn(*mut core::ffi::c_void, *const c_char, u32);

struct ApprovalState {
    callback: Option<(ApprovalCallbackFfi, UserData)>,
    pending: std::collections::HashMap<u32, tokio::sync::oneshot::Sender<bool>>,
    next_id: u32,
    policy: AcceptPolicy,
}

type SharedApproval = Arc<Mutex<ApprovalState>>;

pub struct RifloHost {
    endpoint: RifloEndpoint,
    trusted: Arc<TrustedPeers>,
    pairing: Arc<riflo_net::PairingState>,
    session_conn_rx: tokio::sync::Mutex<mpsc::Receiver<riflo_net::RifloConnection>>,
    advertiser: Mutex<Option<riflo_net::MdnsAdvertiser>>,
    active: ActiveConnections,
    device_name: Arc<RwLock<String>>,
    approval: SharedApproval,
    shutdown_tx: watch::Sender<bool>,
    accept_task: Mutex<Option<tokio::task::JoinHandle<()>>>,
    setup_tasks: Arc<Mutex<Vec<tokio::task::JoinHandle<()>>>>,
    lifecycle: HostLifecycle,
}

/// `riflo_host_accept` çağrıları ham handle üzerinden host'a erişir; shutdown
/// bu sayacı bekleyip accept'i uyandırmadan destroy güvenli hale gelmez.
struct HostLifecycle {
    state: Mutex<HostLifecycleState>,
    accepts_drained: Condvar,
}

struct HostLifecycleState {
    shutdown: bool,
    active_accepts: usize,
}

impl HostLifecycle {
    fn new() -> Self {
        Self {
            state: Mutex::new(HostLifecycleState {
                shutdown: false,
                active_accepts: 0,
            }),
            accepts_drained: Condvar::new(),
        }
    }

    fn enter_accept(&self) -> Option<HostAcceptGuard<'_>> {
        let mut state = self.state.lock().unwrap_or_else(|err| err.into_inner());
        if state.shutdown {
            return None;
        }
        state.active_accepts += 1;
        Some(HostAcceptGuard { lifecycle: self })
    }

    fn begin_shutdown(&self) {
        let mut state = self.state.lock().unwrap_or_else(|err| err.into_inner());
        state.shutdown = true;
    }

    fn wait_accepts_drained(&self) {
        let mut state = self.state.lock().unwrap_or_else(|err| err.into_inner());
        while state.active_accepts > 0 {
            state = self
                .accepts_drained
                .wait(state)
                .unwrap_or_else(|err| err.into_inner());
        }
    }
}

struct HostAcceptGuard<'a> {
    lifecycle: &'a HostLifecycle,
}

impl Drop for HostAcceptGuard<'_> {
    fn drop(&mut self) {
        let mut state = self
            .lifecycle
            .state
            .lock()
            .unwrap_or_else(|err| err.into_inner());
        state.active_accepts = state.active_accepts.saturating_sub(1);
        if state.active_accepts == 0 {
            self.lifecycle.accepts_drained.notify_all();
        }
    }
}

pub struct RifloClient {
    endpoint: RifloEndpoint,
    trusted: Arc<TrustedPeers>,
    pairing: Arc<riflo_net::PairingState>,
    identity: DeviceIdentity,
    device_name: RwLock<String>,
}

pub enum SessionKind {
    Host(Box<HostSession>),
    Client(Box<ClientSession>),
}

type OfferMap = Arc<Mutex<std::collections::HashMap<u32, riflo_net::IncomingOffer>>>;
type FileOfferSlot = Arc<Mutex<Option<(FileOfferCallbackFfi, UserData)>>>;
type RecvProgressSlot = Arc<Mutex<Option<(RecvProgressCallbackFfi, UserData)>>>;
type RecvProgressCallbackFfi =
    extern "C" fn(*mut core::ffi::c_void, u32, u64, u64, i32);
type CursorBitmapCallbackFfi = extern "C" fn(
    *mut core::ffi::c_void,
    u64,
    i16,
    i16,
    u16,
    u16,
    *const u8,
    usize,
);
type CursorBitmapSlot = Arc<Mutex<Option<(CursorBitmapCallbackFfi, UserData)>>>;
type RemoteAudioSlot = Arc<Mutex<Option<(AudioPcmCallbackFfi, UserData)>>>;

pub struct RifloSession {
    kind: Mutex<Option<SessionKind>>,
    dispatcher: Arc<DatagramDispatcher>,
    pending_offers: OfferMap,
    file_offer_slot: FileOfferSlot,
    recv_progress_slot: RecvProgressSlot,
    monitor_select_slot: MonitorSelectSlot,
    monitor_list_slot: MonitorListSlot,
    cursor_bitmap_slot: CursorBitmapSlot,
    remote_audio_slot: RemoteAudioSlot,
    callback_gate: Arc<CallbackGate>,
}

/// FFI user_data yalnızca callback'in gerçekten çalıştığı sırada geçerlidir.
/// close gate'i kapatıp aktif callback'leri bekler; kapanıştan sonra başlayan
/// callback user_data'ya hiç dokunmaz. Böylece Swift tarafı context retain'ini
/// close dönüşünde dengeli salabilir.
struct CallbackGate {
    state: Mutex<CallbackGateState>,
    drained: Condvar,
}

struct CallbackGateState {
    closing: bool,
    active: std::collections::HashMap<std::thread::ThreadId, usize>,
}

impl CallbackGate {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::new(CallbackGateState {
                closing: false,
                active: std::collections::HashMap::new(),
            }),
            drained: Condvar::new(),
        })
    }

    fn enter(self: &Arc<Self>) -> Option<CallbackGateGuard> {
        let mut state = self.state.lock().unwrap_or_else(|err| err.into_inner());
        if state.closing {
            return None;
        }
        *state.active.entry(std::thread::current().id()).or_insert(0) += 1;
        Some(CallbackGateGuard {
            gate: Arc::clone(self),
        })
    }

    fn close_and_wait(&self) {
        let caller = std::thread::current().id();
        let mut state = self.state.lock().unwrap_or_else(|err| err.into_inner());
        state.closing = true;
        loop {
            // close'un callback içinden çağrılması API sözleşmesi dışı; yine de
            // kendi thread'imizi beklemeyip deadlock üretmiyoruz. Normal yolda
            // callback'ler runtime worker'larında olduğundan hepsi bitmeden dönülmez.
            let active_others: usize = state
                .active
                .iter()
                .filter(|(thread, _)| **thread != caller)
                .map(|(_, count)| *count)
                .sum();
            if active_others == 0 {
                return;
            }
            state = self
                .drained
                .wait(state)
                .unwrap_or_else(|err| err.into_inner());
        }
    }
}

struct CallbackGateGuard {
    gate: Arc<CallbackGate>,
}

impl Drop for CallbackGateGuard {
    fn drop(&mut self) {
        let thread = std::thread::current().id();
        let mut state = self
            .gate
            .state
            .lock()
            .unwrap_or_else(|err| err.into_inner());
        if let Some(count) = state.active.get_mut(&thread) {
            *count = count.saturating_sub(1);
            if *count == 0 {
                state.active.remove(&thread);
            }
        }
        if state.active.is_empty() {
            self.gate.drained.notify_all();
        }
    }
}

fn invoke_ffi<F>(gate: &Arc<CallbackGate>, invoke: F)
where
    F: FnOnce(),
{
    if let Some(_active) = gate.enter() {
        invoke();
    }
}

type FileOfferCallbackFfi = extern "C" fn(*mut core::ffi::c_void, u32, *const c_char, u64);
type FileProgressCallbackFfi = extern "C" fn(*mut core::ffi::c_void, u64, u64);
type FileDoneCallbackFfi = extern "C" fn(*mut core::ffi::c_void, i32);
type DirEntryCallbackFfi = extern "C" fn(*mut core::ffi::c_void, *const c_char, u8, u64);

fn setup_file_receiver(
    connection: &riflo_net::RifloConnection,
    gate: Arc<CallbackGate>,
) -> (OfferMap, FileOfferSlot, RecvProgressSlot) {
    let offers: OfferMap = Arc::new(Mutex::new(std::collections::HashMap::new()));
    let slot: FileOfferSlot = Arc::new(Mutex::new(None));
    let progress_slot: RecvProgressSlot = Arc::new(Mutex::new(None));
    let offers_clone = Arc::clone(&offers);
    let slot_clone = Arc::clone(&slot);
    let progress_clone = Arc::clone(&progress_slot);
    let conn = connection.clone();
    let offer_gate = Arc::clone(&gate);
    let callback: riflo_net::OfferCallback = Arc::new(move |offer| {
        let transfer_id = offer.transfer_id;
        let name = offer.name.clone();
        let size = offer.size;
        if let Ok(mut guard) = offers_clone.lock() {
            guard.insert(transfer_id, offer);
        } else {
            return;
        }
        let handler = slot_clone.lock().ok().and_then(|guard| *guard);
        if let Some((callback, user_data)) = handler
            && let Ok(cname) = std::ffi::CString::new(name)
        {
            invoke_ffi(&offer_gate, || {
                callback(user_data.ptr(), transfer_id, cname.as_ptr(), size)
            });
        }
    });
    // slot üzerinden forwarding: kayıt zamanlamasından bağımsız — callback
    // geç kaydedilse bile bir sonraki ilerleme bildiriminde devreye girer
    let progress_gate = Arc::clone(&gate);
    let progress_forward: riflo_net::RecvProgressCallback = Arc::new(
        move |transfer_id, done, total, status| {
            let handler = progress_clone.lock().ok().and_then(|guard| *guard);
            if let Some((cb, user_data)) = handler {
                invoke_ffi(&progress_gate, || {
                    cb(user_data.ptr(), transfer_id, done, total, status)
                });
            }
        },
    );
    runtime().spawn(async move {
        riflo_net::file_accept_loop(conn, callback, progress_forward).await;
    });
    (offers, slot, progress_slot)
}

struct FfiEncoderControl {
    user_data: *mut core::ffi::c_void,
    on_keyframe_request: extern "C" fn(*mut core::ffi::c_void),
    on_bitrate: extern "C" fn(*mut core::ffi::c_void, u32),
    on_fps: extern "C" fn(*mut core::ffi::c_void, u16),
    on_quality: Option<extern "C" fn(*mut core::ffi::c_void, u8)>,
    gate: Arc<CallbackGate>,
}

unsafe impl Send for FfiEncoderControl {}
unsafe impl Sync for FfiEncoderControl {}

impl EncoderControl for FfiEncoderControl {
    fn set_target_bitrate(&self, bitrate: u32) {
        invoke_ffi(&self.gate, || (self.on_bitrate)(self.user_data, bitrate));
    }
    fn set_target_fps(&self, fps: u16) {
        invoke_ffi(&self.gate, || (self.on_fps)(self.user_data, fps));
    }
    fn request_keyframe(&self) {
        invoke_ffi(&self.gate, || (self.on_keyframe_request)(self.user_data));
    }
    fn set_quality(&self, profile: u8) {
        if let Some(callback) = self.on_quality {
            invoke_ffi(&self.gate, || callback(self.user_data, profile));
        }
    }
}

type FrameCallback = extern "C" fn(*mut core::ffi::c_void, u64, u8, bool, *const u8, usize);
type InputCallbackFfi = extern "C" fn(*mut core::ffi::c_void, i32, i32, i32, i64);
type ClipboardCallbackFfi = extern "C" fn(*mut core::ffi::c_void, i32, *const u8, usize);
type AudioPcmCallbackFfi = extern "C" fn(*mut core::ffi::c_void, *const i16, usize);
type MonitorSelectCallbackFfi = extern "C" fn(*mut core::ffi::c_void, u8);
type MonitorListCallbackFfi = extern "C" fn(*mut core::ffi::c_void, *const RifloMonitorInfo, usize);
type MonitorSelectSlot = Arc<Mutex<Option<(MonitorSelectCallbackFfi, UserData)>>>;
type MonitorListSlot = Arc<Mutex<Option<(MonitorListCallbackFfi, UserData)>>>;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct RifloMonitorInfo {
    pub monitor_id: u8,
    pub width: u32,
    pub height: u32,
    pub refresh_mhz: u32,
    pub scale_x100: u16,
    pub position_x: i32,
    pub position_y: i32,
    pub primary: u8,
}

fn clipboard_cb(
    callback: Option<ClipboardCallbackFfi>,
    user_data: UserData,
    gate: Arc<CallbackGate>,
) -> riflo_net::ClipboardCallback {
    Box::new(move |message| {
        let Some(callback) = callback else { return };
        match &message {
            riflo_protocol::ClipboardMessage::Text(text) => {
                invoke_ffi(&gate, || callback(user_data.ptr(), 1, text.as_ptr(), text.len()));
            }
            riflo_protocol::ClipboardMessage::ImagePng(data) => {
                invoke_ffi(&gate, || callback(user_data.ptr(), 2, data.as_ptr(), data.len()));
            }
        }
    })
}

#[repr(C)]
pub struct RifloEncoderCallbacks {
    pub user_data: *mut core::ffi::c_void,
    pub on_keyframe_request: Option<extern "C" fn(*mut core::ffi::c_void)>,
    pub on_bitrate: Option<extern "C" fn(*mut core::ffi::c_void, u32)>,
    pub on_fps: Option<extern "C" fn(*mut core::ffi::c_void, u16)>,
    pub on_quality: Option<extern "C" fn(*mut core::ffi::c_void, u8)>,
}

#[repr(C)]
pub struct RifloTelemetry {
    pub rtt_us: u32,
    pub loss_permille: u32,
    pub fps: u16,
    pub bitrate_bps: u32,
    pub rtt_valid: bool,
}

unsafe fn c_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

fn identity() -> Option<DeviceIdentity> {
    use riflo_crypto::{IdentityStore, KeyringIdentityStore, MemoryIdentityStore};
    // RIFLO_IDENTITY_ACCOUNT overrides the keyring account; used by loopback tests
    // where host and client share one machine but must have distinct identities.
    let account =
        std::env::var("RIFLO_IDENTITY_ACCOUNT").unwrap_or_else(|_| "device-identity".into());
    // RIFLO_IDENTITY_MEMORY=1: keychain yerine process-içi store — test ortamlarında
    // keychain ACL prompt'u headless process'i sonsuz bekletebildiği için testler bunu kullanır.
    // Üretim yolu her zaman keyring'dir.
    // RIFLO_IDENTITY_FILE=<path>: dosya-tabanli kalici kimlik — test harness'inin
    // restart'ta ayni peer id'yi korumasi icin (keychain ad-hoc signed binary'de
    // sessizce basarisiz oluyor, memory store restart'ta sifirlaniyor — ikisi de
    // reconnect recovery e2e testini imkansiz kiliyordu)
    if let Ok(path) = std::env::var("RIFLO_IDENTITY_FILE") {
        use riflo_crypto::FileIdentityStore;
        let store = FileIdentityStore::new(std::path::PathBuf::from(path));
        return store.load_or_create().ok();
    }
    if std::env::var("RIFLO_IDENTITY_MEMORY").as_deref() == Ok("1") {
        use std::collections::HashMap;
        use std::sync::{Arc, OnceLock};
        // account başına tek store — host/client aynı process'te ayrı kimlik alır
        static STORES: OnceLock<std::sync::Mutex<HashMap<String, Arc<MemoryIdentityStore>>>> =
            OnceLock::new();
        let map = STORES.get_or_init(|| std::sync::Mutex::new(HashMap::new()));
        let store = {
            let mut guard = map.lock().ok()?;
            guard
                .entry(account)
                .or_insert_with(|| Arc::new(MemoryIdentityStore::new()))
                .clone()
        };
        return store.load_or_create().ok();
    }
    let store = KeyringIdentityStore::new("ai.riflo", account).ok()?;
    match store.load_or_create() {
        Ok(id) => Some(id),
        Err(err) => {
            log_line!("riflo-ffi: keyring load_or_create failed: {err}");
            None
        }
    }
}

/// Güven listesi role göre ayrıdır. Eskiden istemci ve host aynı listeyi paylaşıyordu:
/// bu Mac'in bağlandığı her cihaz sorulmadan bu Mac'i kontrol edebiliyor, bu Mac'e
/// eşleşen iPhone da "bağlanılabilir cihaz" olarak listeleniyordu.
#[derive(Clone, Copy, PartialEq)]
enum TrustRole {
    /// bağlanabileceğim cihazlar
    Client,
    /// bana bağlanabilecek cihazlar
    Host,
}

fn endpoint_with_identity(role: TrustRole) -> Option<(
    RifloEndpoint,
    Arc<TrustedPeers>,
    Arc<riflo_net::PairingState>,
    DeviceIdentity,
)> {
    let identity = match identity() {
        Some(id) => id,
        None => {
            log_line!("riflo-ffi: identity() failed — keychain erişimi?");
            return None;
        }
    };
    let account = std::env::var("RIFLO_IDENTITY_ACCOUNT")
        .unwrap_or_else(|_| "riflo-default".to_string());
    let shared = format!("{account}-trusted");
    // RIFLO_TRUST_FILE=<path>: harness gibi keychain yazamayan test ortamlarinda
    // trust kayitlari dosyada kalcii olur — restart sonrasi reconnect recovery
    // testi icin sart (peer id RIFLO_IDENTITY_FILE ile korunuyor ama host'un
    // client'a guveni de kalmali)
    let trusted = Arc::new(match std::env::var("RIFLO_TRUST_FILE") {
        Ok(path) => riflo_crypto::TrustedPeers::persistent_file(std::path::PathBuf::from(path)),
        Err(_) => riflo_crypto::TrustedPeers::persistent(&match role {
            TrustRole::Client => shared.clone(),
            TrustRole::Host => format!("{account}-trusted-host"),
        }),
    });
    if let Err(err) = trusted.load() {
        log_line!("riflo-ffi: trusted peer kayıtları yüklenemedi: {err}");
    }
    // An empty inbound list is intentional; outbound trust cannot restore revoked access.
    let pairing = Arc::new(riflo_net::PairingState::new());
    let policy: Arc<dyn TrustPolicy> = Arc::new({
        let trusted = Arc::clone(&trusted);
        let pairing = Arc::clone(&pairing);
        move |peer: &PeerId| {
            riflo_net::TrustPolicy::is_trusted(trusted.as_ref(), peer) || pairing.is_armed()
        }
    });
    let config = EndpointConfig::new(identity.clone(), network_mode(), policy);
    let config = EndpointConfig {
        relay_url: std::env::var("RIFLO_RELAY_URL").ok().filter(|v| !v.is_empty()),
        ..config
    };
    let endpoint = match block_on_anywhere(RifloEndpoint::bind(config)) {
        Ok(ep) => ep,
        Err(err) => {
            log_line!("riflo-ffi: endpoint bind failed: {err}");
            return None;
        }
    };
    Some((endpoint, trusted, pairing, identity))
}

/// Bir aday bağlantının pairing/probe/onay işi accept döngüsünü kilitlememeli:
/// yavaş ya da kötü niyetli tek peer arkasındaki herkesi bekletiyordu. Bu iş
/// artık bağlantı başına ayrı tokio task'inde yürür; shutdown task'leri abort eder.
#[allow(clippy::too_many_arguments)]
async fn process_host_candidate(
    candidate: riflo_net::RifloConnection,
    trusted: Arc<TrustedPeers>,
    pairing: Arc<riflo_net::PairingState>,
    device_name: Arc<RwLock<String>>,
    approval: SharedApproval,
    host_pub: [u8; 32],
    conn_tx: mpsc::Sender<riflo_net::RifloConnection>,
    shutdown_rx: watch::Receiver<bool>,
) {
    if *shutdown_rx.borrow() {
        candidate.close(6, b"host shutdown");
        return;
    }
    let peer = candidate.remote_peer();
    let is_trusted = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes())
        .map(|key| trusted.contains(&key))
        .unwrap_or(false);
    if is_trusted {
        // ters asimetri: host client'i trusted biliyor ama client host'u
        // unutmus/yeniden kurmus ve pairing niyetiyle gelmis olabilir —
        // session path'ine dalsaydik pairing stream'i parse edilemez ve
        // kullanici kilitlenirdi (iki tarafi da unutturmadan kurtulamaz).
        // client connect'te ilk stream'i hemen acar; kind Pairing ise
        // pairing akisina yonlendir, degilse pushback ile session'a birak.
        let probe = tokio::time::timeout(
            std::time::Duration::from_millis(2000),
            candidate.accept_bi_stream(),
        )
        .await;
        if let Ok(Ok((kind, send, recv))) = probe {
            if kind == riflo_protocol::StreamKind::Pairing {
                let name = device_name
                    .read()
                    .map(|guard| guard.clone())
                    .unwrap_or_default();
                // armed degilse verify_pairing reject doner — dogru davranis
                let _ = riflo_net::handle_pairing_stream(
                    &candidate, &pairing, &trusted, &host_pub, &name, send, recv,
                )
                .await;
                return;
            }
            candidate.pushback_bi_stream(kind, send, recv).await;
        }
        // SECURITY.md §7: require-approval politikası — kullanıcı onayı beklenir
        let request = {
            let Ok(mut guard) = approval.lock() else {
                candidate.close(riflo_net::CLOSE_CODE_APPROVAL_REQUIRED, b"approval unavailable");
                return;
            };
            let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()) else {
                candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
                return;
            };
            if guard.policy == AcceptPolicy::RequireApproval
                && !trusted.allows_without_approval(&key)
            {
                let Some((callback, user_data)) = guard.callback else {
                    candidate.close(riflo_net::CLOSE_CODE_APPROVAL_REQUIRED, b"approval unavailable");
                    return;
                };
                let id = guard.next_id;
                guard.next_id += 1;
                let (tx, rx) = tokio::sync::oneshot::channel();
                guard.pending.insert(id, tx);
                let hex = std::ffi::CString::new(key.to_hex()).expect("hex contains no NUL");
                callback(user_data.ptr(), hex.as_ptr(), id);
                Some((id, rx))
            } else {
                None
            }
        };
        if let Some((id, receiver)) = request {
            let approved = tokio::select! {
                _ = candidate.wait_closed() => false,
                decision = tokio::time::timeout(std::time::Duration::from_secs(30), receiver) => {
                    matches!(decision, Ok(Ok(true)))
                }
            };
            if let Ok(mut guard) = approval.lock() {
                guard.pending.remove(&id);
            }
            if !approved {
                candidate.close(riflo_net::CLOSE_CODE_APPROVAL_REQUIRED, b"approval not granted");
                return;
            }
        }
        if *shutdown_rx.borrow() {
            candidate.close(6, b"host shutdown");
            return;
        }
        if !riflo_net::TrustPolicy::is_trusted(trusted.as_ref(), &peer) {
            candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
            return;
        }
        if conn_tx.send(candidate).await.is_err() {
            return;
        }
        return;
    }
    if pairing.is_armed() {
        let name = device_name
            .read()
            .map(|guard| guard.clone())
            .unwrap_or_default();
        let paired = riflo_net::handle_pairing_connection(
            &candidate, &pairing, &trusted, &host_pub, &name,
        )
        .await
        .unwrap_or(false);
        if !paired {
            // normal-connect client pairing handler'a düştü (asimetrik
            // trust: client host'u trusted sanıyor ama host unutmuş) —
            // ayırt edilebilir close ile kapat ki client self-heal edebilsin
            candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
        }
        return;
    }
    candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_create` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_host_create(out_host: *mut *mut RifloHost) -> i32 {
    unsafe { create_host(out_host, AcceptPolicy::AutoAccept) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `out_host` must be writable as documented for `riflo_host_create`.
pub unsafe extern "C" fn riflo_host_create_with_approval(out_host: *mut *mut RifloHost) -> i32 {
    unsafe { create_host(out_host, AcceptPolicy::RequireApproval) }
}

unsafe fn create_host(out_host: *mut *mut RifloHost, policy: AcceptPolicy) -> i32 {
    if out_host.is_null() {
        return -1;
    }
    match endpoint_with_identity(TrustRole::Host) {
        Some((endpoint, trusted, pairing, identity)) => {
            let host_pub = *identity.public_key().as_bytes();
            let (conn_tx, conn_rx) = mpsc::channel(8);
            let active: ActiveConnections = Arc::new(Mutex::new(std::collections::HashMap::new()));
            let device_name: Arc<RwLock<String>> = Arc::new(RwLock::new(String::new()));
            let approval: SharedApproval = Arc::new(Mutex::new(ApprovalState {
                callback: None,
                pending: std::collections::HashMap::new(),
                next_id: 1,
                policy,
            }));
            let (shutdown_tx, shutdown_rx) = watch::channel(false);
            let setup_tasks: Arc<Mutex<Vec<tokio::task::JoinHandle<()>>>> =
                Arc::new(Mutex::new(Vec::new()));
            // Kurulum eşzamanlılığı sınırlı: accept loop hiç bloklanmaz ama
            // kaba kuvvet bağlantıları da sınırsız task biriktiremez.
            let setup_permits = Arc::new(Semaphore::new(32));
            let accept_task = {
                let endpoint = endpoint.clone();
                let trusted = Arc::clone(&trusted);
                let pairing = Arc::clone(&pairing);
                let device_name = Arc::clone(&device_name);
                let approval = Arc::clone(&approval);
                let setup_tasks = Arc::clone(&setup_tasks);
                let setup_permits = Arc::clone(&setup_permits);
                let mut shutdown_rx = shutdown_rx.clone();
                runtime().spawn(async move {
                    loop {
                        let accepted = tokio::select! {
                            changed = shutdown_rx.changed() => {
                                if changed.is_err() || *shutdown_rx.borrow() { break; }
                                continue;
                            }
                            accepted = endpoint.accept() => accepted,
                        };
                        let candidate = match accepted {
                            Ok(candidate) => candidate,
                            Err(riflo_net::NetError::EndpointClosed) => break,
                            Err(_) => continue,
                        };
                        if *shutdown_rx.borrow() {
                            candidate.close(6, b"host shutdown");
                            continue;
                        }
                        let Ok(permit) = Arc::clone(&setup_permits).try_acquire_owned() else {
                            candidate.close(7, b"host busy");
                            continue;
                        };
                        let task = tokio::spawn({
                            let trusted = Arc::clone(&trusted);
                            let pairing = Arc::clone(&pairing);
                            let device_name = Arc::clone(&device_name);
                            let approval = Arc::clone(&approval);
                            let conn_tx = conn_tx.clone();
                            let shutdown_rx = shutdown_rx.clone();
                            async move {
                                let _permit = permit;
                                process_host_candidate(
                                    candidate, trusted, pairing, device_name, approval,
                                    host_pub, conn_tx, shutdown_rx,
                                )
                                .await;
                            }
                        });
                        if let Ok(mut tasks) = setup_tasks.lock() {
                            // shutdown drain'iyle yarışta task ancak bayrak kapalıyken
                            // kaydedilir; drain sonrası gelenler derhal abort edilir.
                            if *shutdown_rx.borrow() {
                                task.abort();
                            } else {
                                tasks.retain(|task| !task.is_finished());
                                tasks.push(task);
                            }
                        } else {
                            task.abort();
                        }
                    }
                })
            };
            unsafe {
                *out_host = Box::into_raw(Box::new(RifloHost {
                    endpoint,
                    trusted,
                    pairing,
                    session_conn_rx: tokio::sync::Mutex::new(conn_rx),
                    advertiser: Mutex::new(None),
                    active,
                    device_name,
                    approval,
                    shutdown_tx,
                    accept_task: Mutex::new(Some(accept_task)),
                    setup_tasks,
                    lifecycle: HostLifecycle::new(),
                }))
            };
            0
        }
        None => -2,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_create` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_client_create(out_client: *mut *mut RifloClient) -> i32 {
    if out_client.is_null() {
        return -1;
    }
    match endpoint_with_identity(TrustRole::Client) {
        Some((endpoint, trusted, pairing, identity)) => {
            unsafe {
                *out_client = Box::into_raw(Box::new(RifloClient {
                    endpoint,
                    trusted,
                    pairing,
                    identity,
                    device_name: RwLock::new(String::new()),
                }))
            };
            0
        }
        None => -2,
    }
}

/// Host kapatma sırası: yeni accept'ler anında reddedilir, bekleyen accept
/// shutdown sinyaliyle uyanır, pairing/onay task'leri abort+join edilir, mDNS
/// ilanı düşer, aktif bağlantılar kapanır ve endpoint accept'i hata ile bitirir.
/// Çağrı döndüğünde FFI accept içindeki kullanıcı callback'leri de bitmiştir —
/// destroy'nin use-after-free olmaması bu sıraya dayanır.
fn shutdown_host_impl(host: &RifloHost) -> i32 {
    host.lifecycle.begin_shutdown();
    let _ = host.shutdown_tx.send(true);
    host.pairing.disarm();
    if let Ok(mut advertiser) = host.advertiser.lock() {
        drop(advertiser.take());
    }
    if let Ok(mut active) = host.active.lock() {
        for (_, connection) in active.drain() {
            if !connection.is_closed() {
                connection.close(6, b"host shutdown");
            }
        }
    }
    if let Ok(mut approval) = host.approval.lock() {
        for (_, sender) in approval.pending.drain() {
            let _ = sender.send(false);
        }
    }
    let setup_tasks: Vec<tokio::task::JoinHandle<()>> = host
        .setup_tasks
        .lock()
        .map(|mut tasks| tasks.drain(..).collect())
        .unwrap_or_default();
    for task in &setup_tasks {
        task.abort();
    }
    block_on_anywhere(async move {
        for task in setup_tasks {
            let _ = task.await;
        }
    });
    block_on_anywhere(host.endpoint.close());
    let accept_task = host
        .accept_task
        .lock()
        .ok()
        .and_then(|mut guard| guard.take());
    if let Some(task) = accept_task {
        block_on_anywhere(async move {
            let _ = task.await;
        });
    }
    host.lifecycle.wait_accepts_drained();
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_shutdown` requires a valid host handle. Idempotent; döndüğünde
/// endpoint+mDNS kapanmış ve bloklu `riflo_host_accept` çağrıları hata ile dönmüştür.
/// Handle sonrasında yalnızca `riflo_host_destroy` ile serbest bırakılmalıdır.
pub unsafe extern "C" fn riflo_host_shutdown(host: *mut RifloHost) -> i32 {
    if host.is_null() {
        return -1;
    }
    shutdown_host_impl(unsafe { &*host })
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_destroy` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
/// Eski ABI kullanıcıları için destroy shutdown'ı da yapar; böylece bloklu accept
/// varken çağrılsa bile handle'ı canlı okuyan kalmadan bellek serbest edilir.
pub unsafe extern "C" fn riflo_host_destroy(host: *mut RifloHost) {
    if !host.is_null() {
        shutdown_host_impl(unsafe { &*host });
        drop(unsafe { Box::from_raw(host) });
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_destroy` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_client_destroy(client: *mut RifloClient) {
    if !client.is_null() {
        drop(unsafe { Box::from_raw(client) });
    }
}

unsafe fn write_peer_id(peer: PeerId, out_buffer: *mut c_char, buffer_len: usize) -> i32 {
    if out_buffer.is_null() {
        return -1;
    }
    let text = peer.to_string();
    if buffer_len <= text.len() {
        return -1;
    }
    unsafe {
        ptr::copy_nonoverlapping(text.as_ptr().cast(), out_buffer, text.len());
        *out_buffer.add(text.len()) = 0;
    }
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_peer_id` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_host_peer_id(
    host: *mut RifloHost,
    out_buffer: *mut c_char,
    buffer_len: usize,
) -> i32 {
    if host.is_null() {
        return -1;
    }
    unsafe { write_peer_id((*host).endpoint.local_peer(), out_buffer, buffer_len) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_peer_id` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_client_peer_id(
    client: *mut RifloClient,
    out_buffer: *mut c_char,
    buffer_len: usize,
) -> i32 {
    if client.is_null() {
        return -1;
    }
    unsafe { write_peer_id((*client).endpoint.local_peer(), out_buffer, buffer_len) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_udp_port` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_host_udp_port(host: *mut RifloHost, out_port: *mut u16) -> i32 {
    if host.is_null() || out_port.is_null() {
        return -1;
    }
    match unsafe { (*host).endpoint.primary_udp_port() } {
        Some(port) => {
            unsafe { *out_port = port };
            0
        }
        None => -2,
    }
}

unsafe fn trust_peer_impl(trusted: &TrustedPeers, peer_id: *const c_char) -> i32 {
    let Some(text) = (unsafe { c_str(peer_id) }) else {
        return -1;
    };
    let Ok(peer) = text.parse::<PeerId>() else {
        return -1;
    };
    let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()) else {
        return -1;
    };
    match trusted.trust(key) {
        Ok(_) => 0,
        Err(_) => -2,
    }
}

fn revoke_peer_impl(trusted: &TrustedPeers, peer_id: *const c_char) -> i32 {
    let Some(text) = (unsafe { c_str(peer_id) }) else {
        return -1;
    };
    let Ok(peer) = text.parse::<PeerId>() else {
        return -1;
    };
    let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()) else {
        return -1;
    };
    match trusted.revoke(&key) {
        Ok(removed) => {
            if removed {
                0
            } else {
                -3
            }
        }
        Err(_) => -2,
    }
}

/// Trusted peer pubkey'lerini hex satırları olarak yazar — SECURITY.md §6
/// kullanıcı peer listesini görebilmeli. Dönüş: yazılan byte sayısı, buffer
/// küçükse gereken boyutun negatifi.
fn trusted_peers_impl(trusted: &TrustedPeers, buf: *mut c_char, buf_len: usize) -> i32 {
    if buf.is_null() || buf_len == 0 {
        return -1;
    }
    let Ok(records) = trusted.records() else {
        return -2;
    };
    let mut lines: Vec<String> = records
        .iter()
        .filter(|rec| !rec.metadata.revoked)
        .map(|rec| {
            format!(
                "{}\t{}\t{}\t{}\t{}",
                rec.public_key.as_bytes().iter().map(|b| format!("{b:02x}")).collect::<String>(),
                rec.metadata.name,
                rec.metadata.paired_at,
                rec.metadata.last_used,
                u8::from(rec.metadata.allow_without_approval && !rec.metadata.revoked)
            )
        })
        .collect();
    lines.sort();
    let text = lines.join("\n");
    let bytes = text.as_bytes();
    if bytes.len() + 1 > buf_len {
        return -((bytes.len() + 1) as i32);
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf.cast::<u8>(), bytes.len());
        *buf.add(bytes.len()).cast::<u8>() = 0;
    }
    bytes.len() as i32
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_trust_peer` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_host_trust_peer(
    host: *mut RifloHost,
    peer_id: *const c_char,
) -> i32 {
    if host.is_null() {
        return -1;
    }
    unsafe { trust_peer_impl(&(*host).trusted, peer_id) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_trust_peer` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_client_trust_peer(
    client: *mut RifloClient,
    peer_id: *const c_char,
) -> i32 {
    if client.is_null() {
        return -1;
    }
    unsafe { trust_peer_impl(&(*client).trusted, peer_id) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_revoke_peer` requires valid non-null handles obtained from the corresponding create function.
pub unsafe extern "C" fn riflo_host_revoke_peer(host: *mut RifloHost, peer_id: *const c_char) -> i32 {
    if host.is_null() {
        return -1;
    }
    let result = unsafe { revoke_peer_impl(&(*host).trusted, peer_id) };
    if result == 0 {
        // spec: silme sonrası açık oturum da sonlandırılır
        if let Ok(peer) = unsafe { c_str(peer_id) }.unwrap_or("").parse::<PeerId>()
            && let Ok(mut guard) = unsafe { &*host }.active.lock()
            && let Some(conn) = guard.remove(peer.as_bytes())
        {
            conn.close(2, b"peer revoked");
        }
    }
    result
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_revoke_peer` requires valid non-null handles obtained from the corresponding create function.
pub unsafe extern "C" fn riflo_client_revoke_peer(
    client: *mut RifloClient,
    peer_id: *const c_char,
) -> i32 {
    if client.is_null() {
        return -1;
    }
    unsafe { revoke_peer_impl(&(*client).trusted, peer_id) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_set_require_approval` requires a valid host handle.
/// SECURITY.md §7: nonzero = her bağlantıda kullanıcı onayı istenir.
pub unsafe extern "C" fn riflo_host_set_require_approval(host: *mut RifloHost, require: i32) -> i32 {
    if host.is_null() {
        return -1;
    }
    if let Ok(mut guard) = unsafe { &*host }.approval.lock() {
        guard.policy = if require != 0 {
            AcceptPolicy::RequireApproval
        } else {
            AcceptPolicy::AutoAccept
        };
        0
    } else {
        -2
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `host` must be valid and `peer_id` must point to a NUL-terminated peer ID.
pub unsafe extern "C" fn riflo_host_set_peer_unattended(
    host: *mut RifloHost,
    peer_id: *const c_char,
    enabled: i32,
) -> i32 {
    if host.is_null() {
        return -1;
    }
    let Some(peer) = (unsafe { c_str(peer_id) }).and_then(|text| text.parse::<PeerId>().ok()) else {
        return -1;
    };
    let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()) else {
        return -1;
    };
    match unsafe { &*host }.trusted.set_allow_without_approval(&key, enabled != 0) {
        Ok(true) => 0,
        Ok(false) => -1,
        Err(_) => -2,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_set_approval_callback` requires a valid host handle.
/// Callback(peer_hex, request_id) UI thread'inden çağrılır; karar
/// `riflo_host_resolve_approval` ile döner.
pub unsafe extern "C" fn riflo_host_set_approval_callback(
    host: *mut RifloHost,
    callback: Option<extern "C" fn(*mut core::ffi::c_void, *const c_char, u32)>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if host.is_null() {
        return -1;
    }
    if let Ok(mut guard) = unsafe { &*host }.approval.lock() {
        guard.callback = callback.map(|cb| (cb, UserData(user_data)));
        0
    } else {
        -2
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_resolve_approval` requires a valid host handle.
pub unsafe extern "C" fn riflo_host_resolve_approval(
    host: *mut RifloHost,
    request_id: u32,
    approved: i32,
) -> i32 {
    if host.is_null() {
        return -1;
    }
    if let Ok(mut guard) = unsafe { &*host }.approval.lock() {
        if let Some(sender) = guard.pending.remove(&request_id) {
            if sender.send(approved != 0).is_ok() { 0 } else { -3 }
        } else {
            -3
        }
    } else {
        -2
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_terminate_all_sessions` requires a valid host handle.
/// SECURITY.md §7 acil kesme: tüm aktif oturum bağlantılarını kapatır.
/// Kapatılan bağlantı sayısını döndürür.
pub unsafe extern "C" fn riflo_host_terminate_all_sessions(host: *mut RifloHost) -> i32 {
    if host.is_null() {
        return -1;
    }
    let mut closed = 0_i32;
    if let Ok(mut guard) = unsafe { &*host }.active.lock() {
        for (_, conn) in guard.drain() {
            if !conn.is_closed() {
                conn.close(3, b"emergency terminate");
                closed += 1;
            }
        }
    }
    closed
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_terminate_peer` requires a valid host handle; `peer_id` must be a
/// readable null-terminated hex string.
/// Yalnızca verilen cihazın oturumunu kapatır — SECURITY.md §6: erişimi kaldırılan
/// cihazın açık oturumu devam etmemeli ama diğer cihazlar bundan etkilenmemeli.
/// Dönüş: 1 oturum kapatıldı, 0 oturumu yoktu, negatif hata.
pub unsafe extern "C" fn riflo_host_terminate_peer(host: *mut RifloHost, peer_id: *const c_char) -> i32 {
    if host.is_null() {
        return -1;
    }
    let Some(text) = (unsafe { c_str(peer_id) }) else {
        return -1;
    };
    let Ok(peer) = text.parse::<PeerId>() else {
        return -1;
    };
    if let Ok(mut guard) = unsafe { &*host }.active.lock() {
        if let Some(conn) = guard.remove(peer.as_bytes()) {
            if !conn.is_closed() {
                conn.close(5, b"access revoked");
                return 1;
            }
        }
    }
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_active_session_count` requires a valid host handle — oturum göstergesi için.
pub unsafe extern "C" fn riflo_host_active_session_count(host: *mut RifloHost) -> i32 {
    if host.is_null() {
        return -1;
    }
    // bayat kayıtlar sayılmaz — conn peer tarafından kapanmış olabilir
    unsafe { &*host }
        .active
        .lock()
        .map(|guard| guard.values().filter(|conn| !conn.is_closed()).count() as i32)
        .unwrap_or(0)
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_trusted_peers` requires valid non-null handles; buf must be writable for buf_len bytes.
pub unsafe extern "C" fn riflo_host_trusted_peers(
    host: *mut RifloHost,
    buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    if host.is_null() {
        return -1;
    }
    unsafe { trusted_peers_impl(&(*host).trusted, buf, buf_len) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_trusted_peers` requires valid non-null handles; buf must be writable for buf_len bytes.
pub unsafe extern "C" fn riflo_client_trusted_peers(
    client: *mut RifloClient,
    buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    if client.is_null() {
        return -1;
    }
    unsafe { trusted_peers_impl(&(*client).trusted, buf, buf_len) }
}

#[derive(Clone, Copy)]
struct UserData(*mut core::ffi::c_void);

unsafe impl Send for UserData {}
unsafe impl Sync for UserData {}

impl UserData {
    const fn ptr(self) -> *mut core::ffi::c_void {
        self.0
    }
}

fn input_to_ffi(message: &InputMessage) -> Option<(i32, i32, i32, i64)> {
    use riflo_protocol::KeyAction;
    let down = |action: &KeyAction| i32::from(matches!(action, KeyAction::Down));
    Some(match message {
        InputMessage::Key { usage_id, action } => (1, *usage_id as i32, down(action), 0),
        InputMessage::MouseMove { mode, x, y } => {
            let kind = match mode {
                riflo_protocol::MouseMoveMode::Absolute => 2,
                riflo_protocol::MouseMoveMode::Relative => 3,
            };
            (kind, *x, *y, 0)
        }
        InputMessage::MouseButton { button, action } => {
            let button_index = match button {
                riflo_protocol::MouseButton::Left => 0,
                riflo_protocol::MouseButton::Right => 1,
                riflo_protocol::MouseButton::Middle => 2,
                riflo_protocol::MouseButton::X1 => 3,
                riflo_protocol::MouseButton::X2 => 4,
            };
            (4, button_index, down(action), 0)
        }
        InputMessage::Scroll { dx, dy } => (5, i32::from(*dx), i32::from(*dy), 0),
        InputMessage::CursorPosition { x, y } => (6, *x, *y, 0),
        InputMessage::CursorShapeRef { hash } => (7, 0, 0, *hash as i64),
        InputMessage::CursorBitmap { hash, .. } => (7, 0, 0, *hash as i64),
    })
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_pairing_begin` requires a valid host handle; `pin_out` must be writable for 7 bytes.
pub unsafe extern "C" fn riflo_host_pairing_begin(
    host: *mut RifloHost,
    ttl_secs: u64,
    pin_out: *mut c_char,
) -> i32 {
    if host.is_null() || pin_out.is_null() {
        return -1;
    }
    match unsafe { &*host }.pairing.arm(ttl_secs) {
        Ok(digits) => {
            unsafe {
                ptr::copy_nonoverlapping(digits.as_ptr().cast(), pin_out, 6);
                *pin_out.add(6) = 0;
            }
            0
        }
        Err(_) => -2,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_set_device_name` requires a valid host handle and null-terminated string.
/// Pairing yanıtında karşı tarafa ilan edilen cihaz adını ayarlar (SECURITY.md §6).
pub unsafe extern "C" fn riflo_host_set_device_name(host: *mut RifloHost, name: *const c_char) -> i32 {
    if host.is_null() {
        return -1;
    }
    let Some(text) = (unsafe { c_str(name) }) else {
        return -1;
    };
    if let Ok(mut guard) = unsafe { &*host }.device_name.write() {
        *guard = text.chars().take(64).collect();
        0
    } else {
        -2
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_set_device_name` requires a valid client handle and null-terminated string.
pub unsafe extern "C" fn riflo_client_set_device_name(client: *mut RifloClient, name: *const c_char) -> i32 {
    if client.is_null() {
        return -1;
    }
    let Some(text) = (unsafe { c_str(name) }) else {
        return -1;
    };
    if let Ok(mut guard) = unsafe { &*client }.device_name.write() {
        *guard = text.chars().take(64).collect();
        0
    } else {
        -2
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_pairing_status` requires a valid host handle.
/// PIN yaşam durumu: 0=disarmed 1=valid 2=expired 3=used-up 4=exhausted.
/// PIN single-use ve kısa ömürlü — UI bayat PIN göstermemeli.
pub unsafe extern "C" fn riflo_host_pairing_status(host: *mut RifloHost) -> i32 {
    if host.is_null() {
        return -1;
    }
    match unsafe { &*host }.pairing.pin_status() {
        riflo_net::PairingPinStatus::Disarmed => 0,
        riflo_net::PairingPinStatus::Valid => 1,
        riflo_net::PairingPinStatus::Expired => 2,
        riflo_net::PairingPinStatus::UsedUp => 3,
        riflo_net::PairingPinStatus::Exhausted => 4,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_pairing_end` requires a valid host handle.
pub unsafe extern "C" fn riflo_host_pairing_end(host: *mut RifloHost) {
    if !host.is_null() {
        unsafe { &*host }.pairing.disarm();
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_pair` requires a valid client handle and valid null-terminated strings.
pub unsafe extern "C" fn riflo_client_pair(
    client: *mut RifloClient,
    host_ip: *const c_char,
    host_port: u16,
    peer_id: *const c_char,
    pin_digits: *const c_char,
) -> i32 {
    if client.is_null() {
        return -1;
    }
    let (Some(ip_text), Some(peer_text), Some(pin_text)) = (
        unsafe { c_str(host_ip) },
        unsafe { c_str(peer_id) },
        unsafe { c_str(pin_digits) },
    ) else {
        return -1;
    };
    let Ok(ip) = ip_text.parse::<IpAddr>() else {
        return -2;
    };
    let Ok(peer) = peer_text.parse::<PeerId>() else {
        return -2;
    };
    // 0.0.0.0 / port 0: cihaz aynı ağda değil — kimlikle relay + delik açma yolu.
    // Güvenlik aynı: QUIC el sıkışması cihaz anahtarlarıyla, eşleşme host'un ekranda
    // gösterdiği tek kullanımlık 2 dk'lık kodla; her kod tek denemede tükenir.
    let discovered = if ip.is_unspecified() || host_port == 0 {
        riflo_net::DiscoveredPeer::remote(peer)
    } else {
        let addr = SocketAddr::new(ip, host_port);
        let Ok(discovered) = riflo_net::DiscoveredPeer::lan(peer, vec![addr]) else {
            return -2;
        };
        discovered
    };
    let accepted = block_on_anywhere(async {
        let client_ref = unsafe { &*client };
        client_ref.pairing.set_open(true);
        let connection = client_ref.endpoint.connect(&discovered).await.ok();
        if connection.is_none() {
            client_ref.pairing.set_open(false);
        }
        let connection = connection?;
        let local_name = client_ref
            .device_name
            .read()
            .map(|guard| guard.clone())
            .unwrap_or_default();
        let outcome = riflo_net::client_pair(&connection, &client_ref.identity, pin_text, &local_name)
            .await
            .ok()?;
        let accepted = outcome.accepted;
        if accepted {
            let key = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()).ok()?;
            client_ref.trusted.trust(key).ok()?;
            // spec: kullanıcı host cihaz adını trusted listesinde görebilmeli
            if !outcome.host_name.is_empty() {
                let _ = client_ref.trusted.set_name(&key, &outcome.host_name);
            }
        }
        connection.close(0, b"pairing done");
        client_ref.pairing.set_open(false);
        Some(accepted)
    });
    match accepted {
        Some(true) => 0,
        Some(false) => -4,
        None => -3,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_accept` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_host_accept(
    host: *mut RifloHost,
    encoder_callbacks: RifloEncoderCallbacks,
    input_callback: Option<InputCallbackFfi>,
    input_user_data: *mut core::ffi::c_void,
    clipboard_callback: Option<ClipboardCallbackFfi>,
    clipboard_user_data: *mut core::ffi::c_void,
    out_session: *mut *mut RifloSession,
) -> i32 {
    if host.is_null() || out_session.is_null() {
        return -1;
    }
    let (Some(on_keyframe), Some(on_bitrate), Some(on_fps)) = (
        encoder_callbacks.on_keyframe_request,
        encoder_callbacks.on_bitrate,
        encoder_callbacks.on_fps,
    ) else {
        return -1;
    };
    // Shutdown ile yarışan accept'ler bu guard sayesinde sayılır; destroy ancak
    // son accept döndükten sonra belleği serbest bırakabilir.
    let Some(_accept_guard) = unsafe { &*host }.lifecycle.enter_accept() else {
        return -4;
    };
    let callback_gate = CallbackGate::new();
    let encoder: Arc<dyn EncoderControl> = Arc::new(FfiEncoderControl {
        user_data: encoder_callbacks.user_data,
        on_keyframe_request: on_keyframe,
        on_bitrate,
        on_fps,
        on_quality: encoder_callbacks.on_quality,
        gate: Arc::clone(&callback_gate),
    });
    let user_data = UserData(input_user_data);
    let input_gate = Arc::clone(&callback_gate);
    let input_cb: riflo_net::InputCallback = Box::new(move |message| {
        if let (Some(callback), Some((kind, a, b, c))) = (input_callback, input_to_ffi(&message)) {
            invoke_ffi(&input_gate, || callback(user_data.ptr(), kind, a, b, c));
        }
    });
    let monitor_select_slot: MonitorSelectSlot = Arc::new(Mutex::new(None));
    let monitor_cb = {
        let slot = Arc::clone(&monitor_select_slot);
        let gate = Arc::clone(&callback_gate);
        Box::new(move |monitor_id: u8| {
            let handler = slot.lock().ok().and_then(|guard| *guard);
            if let Some((callback, user_data)) = handler {
                invoke_ffi(&gate, || callback(user_data.ptr(), monitor_id));
            }
        }) as Box<dyn FnMut(u8) + Send>
    };
    let result = block_on_anywhere(async {
        let host_ref = unsafe { &*host };
        let mut guard = host_ref.session_conn_rx.lock().await;
        // zehirli/bayat conn'leri atla — trusted client'ın re-pair veya kesilmiş bağlantıları
        // kanalda bekleyebilir; HostSession kapalı conn üzerinde kurulamaz. Shutdown
        // sinyali ayrıca izlenir: conn_tx clone'u tutan takılmış bir setup task'i
        // kanalın kapanmasını geciktirse bile accept uyanır.
        let mut shutdown_rx = host_ref.shutdown_tx.subscribe();
        let connection = loop {
            let next = tokio::select! {
                _ = shutdown_rx.changed() => None,
                candidate = guard.recv() => candidate,
            };
            match next {
                Some(candidate) if !candidate.is_closed() => {
                    if riflo_net::TrustPolicy::is_trusted(host_ref.trusted.as_ref(), &candidate.remote_peer()) {
                        break Some(candidate);
                    }
                    candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
                }
                Some(_) => continue,
                None => break None,
            }
        };
        let connection = connection?;
        drop(guard);
        let clipboard_cb = clipboard_cb(
            clipboard_callback,
            UserData(clipboard_user_data),
            Arc::clone(&callback_gate),
        );
        let hello_name = unsafe { &*host }
            .device_name
            .read()
            .map(|guard| guard.clone())
            .unwrap_or_default();
        let session = HostSession::new(
            connection,
            encoder,
            input_cb,
            clipboard_cb,
            1100,
            monitor_cb,
            &hello_name,
        )
        .await
        .ok()?;
        // SECURITY.md §6: revoke sonrası oturum sonlandırma — kayıt session kurulumunda
        // yapılmalı; accept-loop kaydı trusted re-pair conn'lerinin üzerine yazabiliyor
        if let Ok(mut active_guard) = unsafe { &*host }.active.lock() {
            let peer = session.connection().remote_peer();
            let peer_bytes = *peer.as_bytes();
            active_guard.insert(peer_bytes, session.connection().clone());
            // spec: son kullanım zamanı oturum kurulumunda güncellenir
            if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(&peer_bytes) {
                let _ = unsafe { &*host }.trusted.touch(&key);
            }
        }
        let (video_tx, _video_rx) = mpsc::channel(VIDEO_CHANNEL_CAPACITY);
        let (audio_tx, audio_rx) = mpsc::channel(AUDIO_CHANNEL_CAPACITY);
        let dispatcher = Arc::new(DatagramDispatcher::start(
            session.connection().clone(),
            video_tx,
            audio_tx,
        ));
        let remote_audio_slot: RemoteAudioSlot = Arc::new(Mutex::new(None));
        let play_slot = Arc::clone(&remote_audio_slot);
        let play_gate = Arc::clone(&callback_gate);
        tokio::spawn(async move {
            let Ok(mut player) = riflo_net::AudioPlayer::new(3) else {
                return;
            };
            let mut audio_rx = audio_rx;
            let started = std::time::Instant::now();
            let mut playout = tokio::time::interval(std::time::Duration::from_millis(20));
            let mut heard = false;
            let mut last_packet = started;
            loop {
                tokio::select! {
                    datagram = audio_rx.recv() => {
                        let Some(datagram) = datagram else { break };
                        heard = true;
                        last_packet = std::time::Instant::now();
                        let now_us = started.elapsed().as_micros() as i64;
                        let _ = player.insert_datagram(&datagram, now_us);
                    }
                    _ = playout.tick() => {
                        if !heard || last_packet.elapsed() > std::time::Duration::from_secs(1) {
                            continue;
                        }
                        let pcm = player.pop_playout().to_vec();
                        let handler = play_slot.lock().ok().and_then(|guard| *guard);
                        if let Some((callback, user_data)) = handler {
                            invoke_ffi(&play_gate, || {
                                callback(user_data.ptr(), pcm.as_ptr(), pcm.len())
                            });
                        }
                    }
                }
            }
        });
        Some((session, dispatcher, remote_audio_slot))
    });
    match result {
        Some((session, dispatcher, remote_audio_slot)) => {
            let (pending_offers, file_offer_slot, recv_progress_slot) =
                setup_file_receiver(session.connection(), Arc::clone(&callback_gate));
            let boxed = Box::new(RifloSession {
                kind: Mutex::new(Some(SessionKind::Host(Box::new(session)))),
                dispatcher,
                pending_offers,
                file_offer_slot,
                recv_progress_slot,
                monitor_select_slot,
                monitor_list_slot: Arc::new(Mutex::new(None)),
                cursor_bitmap_slot: Arc::new(Mutex::new(None)),
                remote_audio_slot,
                callback_gate,
            });
            unsafe { *out_session = Box::into_raw(boxed) };
            0
        }
        None => -3,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_connect` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_client_connect(
    client: *mut RifloClient,
    host_ip: *const c_char,
    host_port: u16,
    peer_id: *const c_char,
    frame_callback: Option<FrameCallback>,
    frame_user_data: *mut core::ffi::c_void,
    cursor_callback: Option<InputCallbackFfi>,
    cursor_user_data: *mut core::ffi::c_void,
    clipboard_callback: Option<ClipboardCallbackFfi>,
    clipboard_user_data: *mut core::ffi::c_void,
    audio_callback: Option<AudioPcmCallbackFfi>,
    audio_user_data: *mut core::ffi::c_void,
    out_session: *mut *mut RifloSession,
) -> i32 {
    if client.is_null() || out_session.is_null() {
        return -1;
    }
    let (Some(ip_text), Some(peer_text)) = (unsafe { c_str(host_ip) }, unsafe { c_str(peer_id) })
    else {
        return -1;
    };
    let Ok(ip) = ip_text.parse::<IpAddr>() else {
        return -1;
    };
    let Ok(peer) = peer_text.parse::<PeerId>() else {
        return -1;
    };
    let addr = SocketAddr::new(ip, host_port);
    let Ok(discovered) = DiscoveredPeer::lan(peer, vec![addr]) else {
        return -1;
    };
    unsafe {
        connect_impl(
            client,
            discovered,
            peer,
            frame_callback,
            frame_user_data,
            cursor_callback,
            cursor_user_data,
            clipboard_callback,
            clipboard_user_data,
            audio_callback,
            audio_user_data,
            out_session,
        )
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_connect_remote` requires valid handles — yalnızca peer ID ile WAN bağlantısı.
/// Direct adres verilmez; iroh relay+holepunching ile NodeId'ye ulaşır. LAN-only
/// modunda relay kapalı olduğundan bu çağrı büyük olasılıkla başarısız olur.
pub unsafe extern "C" fn riflo_client_connect_remote(
    client: *mut RifloClient,
    peer_id: *const c_char,
    frame_callback: Option<FrameCallback>,
    frame_user_data: *mut core::ffi::c_void,
    cursor_callback: Option<InputCallbackFfi>,
    cursor_user_data: *mut core::ffi::c_void,
    clipboard_callback: Option<ClipboardCallbackFfi>,
    clipboard_user_data: *mut core::ffi::c_void,
    audio_callback: Option<AudioPcmCallbackFfi>,
    audio_user_data: *mut core::ffi::c_void,
    out_session: *mut *mut RifloSession,
) -> i32 {
    if client.is_null() || out_session.is_null() {
        return -1;
    }
    let Some(peer_text) = (unsafe { c_str(peer_id) }) else {
        return -1;
    };
    let Ok(peer) = peer_text.parse::<PeerId>() else {
        return -1;
    };
    let discovered = DiscoveredPeer::remote(peer);
    unsafe {
        connect_impl(
            client,
            discovered,
            peer,
            frame_callback,
            frame_user_data,
            cursor_callback,
            cursor_user_data,
            clipboard_callback,
            clipboard_user_data,
            audio_callback,
            audio_user_data,
            out_session,
        )
    }
}

/// connect implementasyonu — LAN (direct addr'lı) ve WAN (relay) yolları paylaşır.
#[allow(clippy::too_many_arguments)]
unsafe fn connect_impl(
    client: *mut RifloClient,
    discovered: DiscoveredPeer,
    peer: PeerId,
    frame_callback: Option<FrameCallback>,
    frame_user_data: *mut core::ffi::c_void,
    cursor_callback: Option<InputCallbackFfi>,
    cursor_user_data: *mut core::ffi::c_void,
    clipboard_callback: Option<ClipboardCallbackFfi>,
    clipboard_user_data: *mut core::ffi::c_void,
    audio_callback: Option<AudioPcmCallbackFfi>,
    audio_user_data: *mut core::ffi::c_void,
    out_session: *mut *mut RifloSession,
) -> i32 {
    let callback_gate = CallbackGate::new();
    let monitor_list_slot: MonitorListSlot = Arc::new(Mutex::new(None));
    let frame_user_data = UserData(frame_user_data);
    let cursor_user_data = UserData(cursor_user_data);
    let frame_gate = Arc::clone(&callback_gate);
    let frame_cb: riflo_net::FrameCallback = Box::new(move |meta, bytes| {
        if let Some(callback) = frame_callback {
            invoke_ffi(&frame_gate, || {
                callback(
                    frame_user_data.ptr(),
                    meta.capture_ts_ns,
                    meta.codec.as_u8(),
                    meta.keyframe,
                    bytes.as_ptr(),
                    bytes.len(),
                )
            });
        }
    });
    let cursor_bitmap_slot: CursorBitmapSlot = Arc::new(Mutex::new(None));
    let cursor_cb: riflo_net::InputCallback = {
        let bitmap_slot = Arc::clone(&cursor_bitmap_slot);
        let cursor_gate = Arc::clone(&callback_gate);
        Box::new(move |message| {
            if let riflo_protocol::InputMessage::CursorBitmap {
                hash,
                hotspot_x,
                hotspot_y,
                width,
                height,
                rgba,
            } = &message
            {
                let handler = bitmap_slot.lock().ok().and_then(|guard| *guard);
                if let Some((callback, user_data)) = handler {
                    invoke_ffi(&cursor_gate, || {
                        callback(
                            user_data.ptr(),
                            *hash,
                            *hotspot_x,
                            *hotspot_y,
                            *width,
                            *height,
                            rgba.as_ptr(),
                            rgba.len(),
                        )
                    });
                }
                return;
            }
            if let (Some(callback), Some((kind, a, b, c))) =
                (cursor_callback, input_to_ffi(&message))
            {
                invoke_ffi(&cursor_gate, || callback(cursor_user_data.ptr(), kind, a, b, c));
            }
        })
    };

    let connect_failure = std::sync::atomic::AtomicI32::new(-3);
    let result = block_on_anywhere(async {
        let connection = unsafe { (*client).endpoint.connect(&discovered) }
            .await
            .ok()?;
        let conn_probe = connection.clone();
        let (video_tx, video_rx) = mpsc::channel(VIDEO_CHANNEL_CAPACITY);
        let (audio_tx, audio_rx) = mpsc::channel(AUDIO_CHANNEL_CAPACITY);
        let dispatcher = Arc::new(DatagramDispatcher::start(
            connection.clone(),
            video_tx,
            audio_tx,
        ));
        let clipboard_cb = clipboard_cb(
            clipboard_callback,
            UserData(clipboard_user_data),
            Arc::clone(&callback_gate),
        );
        let audio_user_data = UserData(audio_user_data);
        let audio_gate = Arc::clone(&callback_gate);
        let audio_cb: riflo_net::AudioPcmCallback = Box::new(move |pcm| {
            if let Some(callback) = audio_callback {
                invoke_ffi(&audio_gate, || callback(audio_user_data.ptr(), pcm.as_ptr(), pcm.len()));
            }
        });
        let monitor_list_cb: riflo_net::MonitorListCallback = {
            let slot = Arc::clone(&monitor_list_slot);
            let monitor_gate = Arc::clone(&callback_gate);
            Box::new(move |monitors| {
                let handler = slot.lock().ok().and_then(|guard| *guard);
                if let Some((callback, user_data)) = handler {
                    let mut wire: Vec<RifloMonitorInfo> = monitors
                        .iter()
                        .map(|m| RifloMonitorInfo {
                            monitor_id: m.monitor_id,
                            width: m.width,
                            height: m.height,
                            refresh_mhz: m.refresh_mhz,
                            scale_x100: m.scale_x100,
                            position_x: m.position_x,
                            position_y: m.position_y,
                            primary: u8::from(m.primary),
                        })
                        .collect();
                    invoke_ffi(&monitor_gate, || {
                        callback(user_data.ptr(), wire.as_mut_ptr(), wire.len())
                    });
                }
            })
        };
        let session = match ClientSession::new(
            connection,
            Arc::clone(&dispatcher),
            riflo_net::ClientMediaPipeline {
                video_rx,
                audio_rx,
                frame_callback: frame_cb,
                cursor_callback: cursor_cb,
                clipboard_callback: clipboard_cb,
                audio_pcm_callback: audio_cb,
                monitor_list_callback: monitor_list_cb,
            },
            ReassemblerConfig::default(),
        )
        .await
        {
            Ok(session) => {
                // post-setup race: pairing-armed host'un untrusted close'u session
                // kurulumu tamamlandıktan hemen sonra da gelebilir — kurulum birkaç
                // roundtrip sürdüğünden close çoğunlukla çoktan inmiş olur; zero-cost
                // kontrol. in-flight race'inde kaçar — kabul edilebilir residual risk.
                if conn_probe.closed_as_untrusted() {
                    connect_failure.store(-10, std::sync::atomic::Ordering::Relaxed);
                    return None;
                }
                session
            }
            Err(err) => {
                // asimetrik trust self-heal: host bizi untrusted close'uyla reddettiyse
                // generic hata yerine ayırt edilebilir sinyal — client stale trust'ını
                // düşürüp re-pair akışı açabilir
                let code = match err {
                    riflo_net::NetError::HostRejectedUntrusted => -10,
                    riflo_net::NetError::HostApprovalNotGranted => -11,
                    _ if conn_probe.closed_as_untrusted() => -10,
                    _ => -3,
                };
                connect_failure.store(code, std::sync::atomic::Ordering::Relaxed);
                log_line!("riflo-ffi: client session kurulumu başarısız: {err}");
                return None;
            }
        };
        // spec: son kullanım zamanı oturum kurulumunda güncellenir
        if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(peer.as_bytes()) {
            let _ = unsafe { &*client }.trusted.touch(&key);
        }
        Some((session, dispatcher))
    });
    match result {
        Some((session, dispatcher)) => {
            let (pending_offers, file_offer_slot, recv_progress_slot) =
                setup_file_receiver(session.connection(), Arc::clone(&callback_gate));
            let boxed = Box::new(RifloSession {
                kind: Mutex::new(Some(SessionKind::Client(Box::new(session)))),
                dispatcher,
                pending_offers,
                file_offer_slot,
                recv_progress_slot,
                monitor_select_slot: Arc::new(Mutex::new(None)),
                monitor_list_slot,
                cursor_bitmap_slot,
                remote_audio_slot: Arc::new(Mutex::new(None)),
                callback_gate,
            });
            unsafe { *out_session = Box::into_raw(boxed) };
            0
        }
        None => connect_failure.load(std::sync::atomic::Ordering::Relaxed),
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_port` requires a valid host handle — birincil UDP portunu döndürür,
/// yoksa 0. QR pairing payload'unda LAN uç adresi için kullanılır.
pub unsafe extern "C" fn riflo_host_port(host: *mut RifloHost) -> u16 {
    if host.is_null() {
        return 0;
    }
    unsafe { &*host }.endpoint.primary_udp_port().unwrap_or(0)
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_host_network_change` requires a valid host handle.
/// Ağ değişiminde (WiFi↔hücresel, VPN açılışı) çağrılmalı — iroh migration'ı tetikler.
/// Çoğu sistemde iroh otomatik algılar ama mobil platformlarda native erişim sınırlıdır;
/// çağırmak zararsızdır.
pub unsafe extern "C" fn riflo_host_network_change(host: *mut RifloHost) -> i32 {
    if host.is_null() {
        return -1;
    }
    let endpoint = unsafe { &*host }.endpoint.clone();
    runtime().spawn(async move {
        endpoint.network_change_notify().await;
    });
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_client_network_change` requires a valid client handle.
pub unsafe extern "C" fn riflo_client_network_change(client: *mut RifloClient) -> i32 {
    if client.is_null() {
        return -1;
    }
    let endpoint = unsafe { &*client }.endpoint.clone();
    runtime().spawn(async move {
        endpoint.network_change_notify().await;
    });
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_is_closed` requires a valid session handle — bağlantı koptuğunda 1 döner.
/// Client tarafında bağlantı kaybını algılamanın tek güvenilir yolu; UI polling ile kullanır.
pub unsafe extern "C" fn riflo_session_is_closed(session: *mut RifloSession) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => i32::from(host.connection().is_closed()),
        Some(SessionKind::Client(client)) => i32::from(client.connection().is_closed()),
        None => 1,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_closed_untrusted` requires a valid session handle — bağlantı host'un
/// auth-failure close'uyla (untrusted/pairing-armed rejection) kapandıysa 1 döner.
/// Kapandıysa ama auth-failure değilse ya da hâlâ açıksa 0; hata durumunda negatif.
pub unsafe extern "C" fn riflo_session_closed_untrusted(session: *mut RifloSession) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => i32::from(host.connection().closed_as_untrusted()),
        Some(SessionKind::Client(client)) => i32::from(client.connection().closed_as_untrusted()),
        None => 0,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_close_reason` requires a valid session handle ve yazılabilir buffer —
/// QUIC close reason'ın okunabilir özetini (ApplicationClosed kodu dahil) null-terminated
/// yazar; bağlantı hâlâ açıksa "açık" yazar. Dönüş: yazılan byte sayısı (null hariç), hata -1/-2.
pub unsafe extern "C" fn riflo_session_close_reason(
    session: *mut RifloSession,
    out_buffer: *mut c_char,
    buffer_len: usize,
) -> i32 {
    if session.is_null() || out_buffer.is_null() || buffer_len == 0 {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let text = match guard.as_ref() {
        Some(SessionKind::Host(host)) => host.connection().close_reason_text(),
        Some(SessionKind::Client(client)) => client.connection().close_reason_text(),
        None => "session dropped".to_string(),
    };
    let bytes = text.as_bytes();
    let copy_len = bytes.len().min(buffer_len - 1);
    unsafe {
        ptr::copy_nonoverlapping(bytes.as_ptr().cast(), out_buffer, copy_len);
        *out_buffer.add(copy_len) = 0;
    }
    copy_len as i32
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_send_video` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_send_video(
    session: *mut RifloSession,
    data: *const u8,
    len: usize,
    pts_ns: u64,
    codec: u8,
    keyframe: bool,
) -> i32 {
    if session.is_null() || data.is_null() || len == 0 {
        return -1;
    }
    let payload = unsafe { std::slice::from_raw_parts(data, len) };
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => {
            let codec = riflo_protocol::Codec::try_from(codec).unwrap_or(riflo_protocol::Codec::Hevc);
        match host.send_video_frame(payload, pts_ns, codec, 0, keyframe) {
                Ok(_) => 0,
                Err(_) => -3,
            }
        }
        _ => -4,
    }
}

unsafe fn send_input(session: *mut RifloSession, message: InputMessage) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let rc = match guard.as_ref() {
        Some(SessionKind::Client(client)) => runtime()
            .block_on(client.send_input(message))
            .map(|()| 0)
            .unwrap_or(-3),
        _ => -4,
    };
    rc
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_send_key_input` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_send_key_input(
    session: *mut RifloSession,
    usage_id: u32,
    down: bool,
) -> i32 {
    unsafe {
        send_input(
            session,
            InputMessage::Key {
                usage_id,
                action: if down {
                    riflo_protocol::KeyAction::Down
                } else {
                    riflo_protocol::KeyAction::Up
                },
            },
        )
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_send_mouse_move` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_send_mouse_move(
    session: *mut RifloSession,
    relative: bool,
    x: i32,
    y: i32,
) -> i32 {
    unsafe {
        send_input(
            session,
            InputMessage::MouseMove {
                mode: if relative {
                    riflo_protocol::MouseMoveMode::Relative
                } else {
                    riflo_protocol::MouseMoveMode::Absolute
                },
                x,
                y,
            },
        )
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_send_mouse_button` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_send_mouse_button(
    session: *mut RifloSession,
    button: u8,
    down: bool,
) -> i32 {
    let button = match button {
        0 => riflo_protocol::MouseButton::Left,
        1 => riflo_protocol::MouseButton::Right,
        2 => riflo_protocol::MouseButton::Middle,
        3 => riflo_protocol::MouseButton::X1,
        4 => riflo_protocol::MouseButton::X2,
        _ => return -1,
    };
    unsafe {
        send_input(
            session,
            InputMessage::MouseButton {
                button,
                action: if down {
                    riflo_protocol::KeyAction::Down
                } else {
                    riflo_protocol::KeyAction::Up
                },
            },
        )
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_send_scroll` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_send_scroll(
    session: *mut RifloSession,
    dx: i16,
    dy: i16,
) -> i32 {
    unsafe { send_input(session, InputMessage::Scroll { dx, dy }) }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_request_keyframe` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_request_keyframe(session: *mut RifloSession) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Client(client)) => runtime()
            .block_on(client.request_keyframe())
            .map(|()| 0)
            .unwrap_or(-3),
        _ => -4,
    }
}

#[unsafe(no_mangle)]
/// Kalite profili gönderir (yalnızca client oturumu): 0=Fluent, 1=Balanced, 2=Sharp.
/// # Safety
/// `riflo_session_set_quality` requires valid non-null handles obtained from the corresponding create function.
pub unsafe extern "C" fn riflo_session_set_quality(session: *mut RifloSession, quality: u8) -> i32 {
    if session.is_null() {
        return -1;
    }
    let profile = match riflo_protocol::Quality::try_from(quality) {
        Ok(profile) => profile,
        Err(_) => return -5,
    };
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Client(client)) => runtime()
            .block_on(client.send_quality_profile(profile))
            .map(|()| 0)
            .unwrap_or(-3),
        _ => -4,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_measure_rtt_us` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_measure_rtt_us(
    session: *mut RifloSession,
    out_rtt_us: *mut u32,
) -> i32 {
    if session.is_null() || out_rtt_us.is_null() {
        return -1;
    }
    let dispatcher = Arc::clone(&unsafe { &(*session) }.dispatcher);
    let result = block_on_anywhere(dispatcher.measure_rtt(std::time::Duration::from_millis(800)));
    match result {
        Ok(rtt) => {
            unsafe { *out_rtt_us = rtt.as_micros() as u32 };
            0
        }
        Err(_) => -3,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_telemetry` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_telemetry(
    session: *mut RifloSession,
    out_telemetry: *mut RifloTelemetry,
) -> i32 {
    if session.is_null() || out_telemetry.is_null() {
        return -1;
    }
    let dispatcher = Arc::clone(&unsafe { &(*session) }.dispatcher);
    let stats = dispatcher.stats();
    let loss = dispatcher.loss_permille();
    unsafe {
        (*out_telemetry).loss_permille = u32::from(loss);
        (*out_telemetry).fps = 0;
        (*out_telemetry).bitrate_bps = 0;
        (*out_telemetry).rtt_valid = false;
        let _ = stats;
    }
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_close` requires valid non-null handles obtained from the corresponding create function;
/// out pointers must be writable, input pointers readable for their documented length.
pub unsafe extern "C" fn riflo_session_close(session: *mut RifloSession) {
    if session.is_null() {
        return;
    }
    let boxed = unsafe { Box::from_raw(session) };
    // Kapanıştan sonra hiçbir FFI callback user_data'ya dokunmaz; aktif olanlar
    // bitmeden close dönmez. Swift context release'i bu garantiye dayanır.
    boxed.callback_gate.close_and_wait();
    if let Ok(mut guard) = boxed.kind.lock()
        && let Some(kind) = guard.take()
    {
        match kind {
            SessionKind::Host(host) => host.shutdown(),
            SessionKind::Client(client) => client.shutdown(),
        }
    }
}

/// Host imleç görüntüsü. `rgba` uzunluğu `width * height * 4`, en fazla 256×256.
/// # Safety
/// `rgba` bu uzunlukta okunabilir olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_session_send_cursor_bitmap(
    session: *mut RifloSession,
    hash: u64,
    hotspot_x: i16,
    hotspot_y: i16,
    width: u16,
    height: u16,
    rgba: *const u8,
    len: usize,
) -> i32 {
    if session.is_null() || rgba.is_null() || width == 0 || height == 0 || width > 256 || height > 256
    {
        return -1;
    }
    let expected = usize::from(width) * usize::from(height) * 4;
    if len != expected {
        return -1;
    }
    let pixels = unsafe { std::slice::from_raw_parts(rgba, len) }.to_vec();
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => runtime()
            .block_on(host.send_cursor_update(
                riflo_protocol::InputMessage::CursorBitmap {
                    hash,
                    hotspot_x,
                    hotspot_y,
                    width,
                    height,
                    rgba: pixels,
                },
            ))
            .map(|()| 0)
            .unwrap_or(-3),
        _ => -4,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `session` geçerli bir istemci oturumu olmalı. `callback` nil ise kayıt silinir.
pub unsafe extern "C" fn riflo_session_set_cursor_bitmap_callback(
    session: *mut RifloSession,
    callback: Option<CursorBitmapCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let slot = Arc::clone(&unsafe { &*session }.cursor_bitmap_slot);
    let Ok(mut guard) = slot.lock() else {
        return -2;
    };
    *guard = callback.map(|callback| (callback, UserData(user_data)));
    0
}

/// Host imleç konumu, normalleştirilmiş 0…65535.
/// # Safety
/// Geçerli bir host oturumu gerektirir.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_session_send_cursor_position(
    session: *mut RifloSession,
    x: i32,
    y: i32,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => runtime()
            .block_on(
                host.send_cursor_update(riflo_protocol::InputMessage::CursorPosition { x, y }),
            )
            .map(|()| 0)
            .unwrap_or(-3),
        _ => -4,
    }
}

/// Sends one or more 20ms stereo 48kHz PCM frames (host direction).
/// # Safety
/// Requires a valid session handle; `pcm` must be readable for `samples` i16 values,
/// and `samples` must be a multiple of 1920 (960 samples x 2 channels per 20ms frame).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_session_send_audio_pcm(
    session: *mut RifloSession,
    pcm: *const i16,
    samples: usize,
) -> i32 {
    if session.is_null() || pcm.is_null() || samples == 0 {
        return -1;
    }
    let data = unsafe { std::slice::from_raw_parts(pcm, samples) };
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => match host.send_audio_pcm(data) {
            Ok(_) => 0,
            Err(_) => -3,
        },
        Some(SessionKind::Client(client)) => match client.send_audio_pcm(data) {
            Ok(_) => 0,
            Err(_) => -3,
        },
        None => -4,
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `session` geçerli bir host oturumu olmalı. `callback` nil ise kayıt silinir.
pub unsafe extern "C" fn riflo_session_set_remote_audio_callback(
    session: *mut RifloSession,
    callback: Option<AudioPcmCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let slot = Arc::clone(&unsafe { &*session }.remote_audio_slot);
    let Ok(mut guard) = slot.lock() else {
        return -2;
    };
    *guard = callback.map(|callback| (callback, UserData(user_data)));
    0
}

/// Sends clipboard text on an established session.
/// # Safety
/// Requires a valid session handle; `text` must be a valid null-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_session_send_clipboard_text(
    session: *mut RifloSession,
    text: *const c_char,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let Some(text) = (unsafe { c_str(text) }) else {
        return -1;
    };
    let message = riflo_protocol::ClipboardMessage::Text(text.to_owned());
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let result = match guard.as_ref() {
        Some(SessionKind::Host(host)) => block_on_anywhere(host.send_clipboard(&message)),
        Some(SessionKind::Client(client)) => block_on_anywhere(client.send_clipboard(&message)),
        None => return -4,
    };
    match result {
        Ok(()) => 0,
        Err(_) => -3,
    }
}

/// Sends clipboard PNG image bytes on an established session.
/// # Safety
/// Requires a valid session handle; `data` must be readable for `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_session_send_clipboard_png(
    session: *mut RifloSession,
    data: *const u8,
    len: usize,
) -> i32 {
    if session.is_null() || data.is_null() || len == 0 {
        return -1;
    }
    // pano görseli akışı kilitlemesin: 16 MB üzeri reddedilir (8K ekran görüntüsü ~10 MB)
    if len > 16 * 1024 * 1024 {
        return -1;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data, len) }.to_vec();
    let message = riflo_protocol::ClipboardMessage::ImagePng(bytes);
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let result = match guard.as_ref() {
        Some(SessionKind::Host(host)) => block_on_anywhere(host.send_clipboard(&message)),
        Some(SessionKind::Client(client)) => block_on_anywhere(client.send_clipboard(&message)),
        None => return -4,
    };
    match result {
        Ok(()) => 0,
        Err(_) => -3,
    }
}

/// Sohbet mesajı alındığında çağrılır; `text` yalnızca callback süresince geçerli.
pub type ChatCallbackFfi = unsafe extern "C" fn(user_data: *mut core::ffi::c_void, text: *const c_char);

#[unsafe(no_mangle)]
/// # Safety
/// Requires a valid session handle. Callback çağrısı Rust tarafında yapılır — Swift tarafı metni kopyalamalı.
pub unsafe extern "C" fn riflo_session_set_chat_callback(
    session: *mut RifloSession,
    callback: Option<ChatCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let user_data = UserData(user_data);
    let gate = Arc::clone(&unsafe { &*session }.callback_gate);
    let cb: Box<dyn FnMut(String) + Send> = Box::new(move |text| {
        if let Some(callback) = callback {
            if let Ok(cstring) = std::ffi::CString::new(text) {
                invoke_ffi(&gate, || unsafe { callback(user_data.ptr(), cstring.as_ptr()) });
            }
        }
    });
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => host.set_chat_callback(cb),
        Some(SessionKind::Client(client)) => client.set_chat_callback(cb),
        None => return -4,
    }
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// Requires a valid session handle; `text` null-terminated UTF-8 olmalı.
pub unsafe extern "C" fn riflo_session_send_chat(
    session: *mut RifloSession,
    text: *const c_char,
) -> i32 {
    if session.is_null() || text.is_null() {
        return -1;
    }
    let text = match unsafe { std::ffi::CStr::from_ptr(text) }.to_str() {
        Ok(value) => value.to_string(),
        Err(_) => return -2,
    };
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let result = match guard.as_ref() {
        Some(SessionKind::Host(host)) => block_on_anywhere(host.send_chat(text)),
        Some(SessionKind::Client(client)) => block_on_anywhere(client.send_chat(text)),
        None => return -4,
    };
    match result {
        Ok(()) => 0,
        Err(_) => -3,
    }
}

#[unsafe(no_mangle)]
/// # Safety
pub unsafe extern "C" fn riflo_session_announce_capabilities(
    session: *mut RifloSession,
    capabilities: u64,
    max_fps: u16,
    max_width: u32,
    max_height: u32,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let message = riflo_protocol::ControlMessage::Capabilities {
        capabilities,
        max_fps,
        max_width,
        max_height,
    };
    let result = match guard.as_ref() {
        Some(SessionKind::Host(host)) => block_on_anywhere(host.send_control(message)),
        Some(SessionKind::Client(client)) => block_on_anywhere(client.send_control(message)),
        None => return -4,
    };
    match result {
        Ok(()) => 0,
        Err(_) => -3,
    }
}

#[unsafe(no_mangle)]
/// # Safety
///
/// `out` dört u32'lık diziye işaret etmeli: [capabilities_lo, capabilities_hi, max_fps, max_width]; max_height döndürülmez — genişletme gerektiğinde yeni export.
/// Basitleştirilmiş düzen: out[0]=capabilities (u64 sığar — bit 0-7 kullanımda), out[1]=max_fps, out[2]=max_width, out[3]=max_height.
pub unsafe extern "C" fn riflo_session_peer_capabilities(
    session: *mut RifloSession,
    out: *mut u32,
) -> i32 {
    if session.is_null() || out.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    let caps = match guard.as_ref() {
        Some(SessionKind::Host(host)) => host.peer_capabilities(),
        Some(SessionKind::Client(client)) => client.peer_capabilities(),
        None => return -4,
    };
    match caps {
        Some((capabilities, max_fps, max_width, max_height)) => unsafe {
            *out = capabilities as u32;
            *out.add(1) = u32::from(max_fps);
            *out.add(2) = max_width;
            *out.add(3) = max_height;
        },
        None => return -5,
    }
    0
}

type DiscoveryCallbackFfi = extern "C" fn(
    *mut core::ffi::c_void,
    *const c_char,
    *const c_char,
    *const c_char,
    u16,
    *const c_char,
    *const c_char,
);

pub struct RifloDiscovery {
    task: tokio::task::JoinHandle<()>,
}

/// # Safety
/// `riflo_host_advertise` requires a valid host handle; `device_name` must be a valid
/// null-terminated UTF-8 string or null for the default name.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_host_advertise(
    host: *mut RifloHost,
    device_name: *const c_char,
    mac_hex: *const c_char,
) -> i32 {
    if host.is_null() {
        return -1;
    }
    let name = unsafe { c_str(device_name) }
        .unwrap_or("riflo-host")
        .to_owned();
    let Some(port) = (unsafe { (*host).endpoint.primary_udp_port() }) else {
        return -2;
    };
    let peer = unsafe { (*host).endpoint.local_peer() };
    let Ok(ports) = MdnsPorts::single(port) else {
        return -2;
    };
    // WoL MAC — spec §12: yanlış format reddedilir (12 hex karakter ya da null)
    let mac: Option<[u8; 6]> = if mac_hex.is_null() {
        None
    } else {
        let hex = unsafe { c_str(mac_hex) }.unwrap_or("");
        if hex.len() != 12 {
            return -4;
        }
        let mut mac = [0u8; 6];
        let mut valid = true;
        for (index, byte) in mac.iter_mut().enumerate() {
            match u8::from_str_radix(&hex[index * 2..index * 2 + 2], 16) {
                Ok(value) => *byte = value,
                Err(_) => {
                    valid = false;
                    break;
                }
            }
        }
        if !valid {
            return -4;
        }
        Some(mac)
    };
    match MdnsAdvertiser::start(peer, ports, &name, mac) {
        Ok(advertiser) => {
            if let Ok(mut guard) = unsafe { &(*host) }.advertiser.lock() {
                *guard = Some(advertiser);
                0
            } else {
                -2
            }
        }
        Err(_) => -3,
    }
}

/// # Safety
/// `riflo_discovery_start` invokes the callback on a runtime worker thread; string pointers
/// are valid only for the duration of the callback and must be copied if retained.
/// A callback with an empty `ip` and port 0 means the peer disappeared from the network.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_discovery_start(
    callback: Option<DiscoveryCallbackFfi>,
    user_data: *mut core::ffi::c_void,
    out_discovery: *mut *mut RifloDiscovery,
) -> i32 {
    let Some(callback) = callback else {
        return -1;
    };
    if out_discovery.is_null() {
        return -1;
    }
    let user_data = UserData(user_data);
    let started = block_on_anywhere(async {
        let browser = std::sync::Arc::new(MdnsBrowser::start().ok()?);
        let task = tokio::spawn(async move {
            // fullname → peer: Lost olayı yalnızca servis adını taşır
            let known: std::sync::Arc<Mutex<std::collections::HashMap<String, String>>> =
                Default::default();
            let verifier = {
                let browser = std::sync::Arc::clone(&browser);
                let known = std::sync::Arc::clone(&known);
                tokio::spawn(async move {
                    loop {
                        tokio::time::sleep(std::time::Duration::from_secs(20)).await;
                        let names: Vec<String> = known
                            .lock()
                            .map(|map| map.keys().cloned().collect())
                            .unwrap_or_default();
                        for name in names {
                            browser.verify(&name, std::time::Duration::from_secs(5));
                        }
                    }
                })
            };
            let empty = std::ffi::CString::default();
            while let Ok(event) = browser.next_event().await {
                match event {
                    riflo_net::BrowseEvent::Found(peer) => {
                        let peer_text = peer.peer_id.to_string();
                        if let (Some(service), Ok(mut map)) = (peer.service_name.clone(), known.lock()) {
                            map.insert(service, peer_text.clone());
                        }
                        let id = std::ffi::CString::new(peer_text).unwrap_or_default();
                        let name = std::ffi::CString::new(peer.device_name.clone().unwrap_or_default())
                            .unwrap_or_default();
                        let (ip, port) = peer
                            .direct_addrs
                            .first()
                            .map(|addr| (addr.ip().to_string(), addr.port()))
                            .unwrap_or_else(|| (String::new(), 0));
                        let ip_c = std::ffi::CString::new(ip).unwrap_or_default();
                        let mac_hex = peer
                            .mac
                            .map(|mac| mac.iter().map(|byte| format!("{byte:02x}")).collect::<String>())
                            .unwrap_or_default();
                        let mac_c = std::ffi::CString::new(mac_hex).unwrap_or_default();
                        let os_c = std::ffi::CString::new(peer.platform.clone().unwrap_or_default())
                            .unwrap_or_default();
                        callback(
                            user_data.ptr(),
                            id.as_ptr(),
                            name.as_ptr(),
                            ip_c.as_ptr(),
                            port,
                            mac_c.as_ptr(),
                            os_c.as_ptr(),
                        );
                    }
                    riflo_net::BrowseEvent::Lost(fullname) => {
                        let removed = known.lock().ok().and_then(|mut map| map.remove(&fullname));
                        if let Some(peer_text) = removed {
                            // kayıp sinyali: boş ip + port 0
                            let id = std::ffi::CString::new(peer_text).unwrap_or_default();
                            callback(
                                user_data.ptr(),
                                id.as_ptr(),
                                empty.as_ptr(),
                                empty.as_ptr(),
                                0,
                                empty.as_ptr(),
                                empty.as_ptr(),
                            );
                        }
                    }
                }
            }
            verifier.abort();
        });
        Some(task)
    });
    match started {
        Some(task) => {
            unsafe { *out_discovery = Box::into_raw(Box::new(RifloDiscovery { task })) };
            0
        }
        None => -2,
    }
}

/// # Safety
/// `riflo_discovery_stop` consumes the handle; it must not be used afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_discovery_stop(discovery: *mut RifloDiscovery) {
    if discovery.is_null() {
        return;
    }
    let boxed = unsafe { Box::from_raw(discovery) };
    boxed.task.abort();
}

/// Maps a macOS virtual keycode to a USB HID usage id.
/// Returns 0 when the keycode is unmapped; always safe to call.
#[unsafe(no_mangle)]
pub extern "C" fn riflo_input_macos_keycode_to_usage(keycode: u16) -> u32 {
    riflo_input::macos::keycode_to_usage(keycode).unwrap_or(0)
}

/// Maps a Windows virtual scancode to a USB HID usage id.
/// Returns 0 when unmapped; always safe to call.
#[unsafe(no_mangle)]
pub extern "C" fn riflo_input_windows_scancode_to_usage(scancode: u16) -> u32 {
    riflo_input::windows::scancode_to_usage(scancode).unwrap_or(0)
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_set_file_offer_callback` requires a valid session handle.
pub unsafe extern "C" fn riflo_session_set_file_offer_callback(
    session: *mut RifloSession,
    callback: Option<FileOfferCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let Some(callback) = callback else {
        if let Ok(mut guard) = unsafe { &*session }.file_offer_slot.lock() {
            *guard = None;
        }
        return 0;
    };
    if let Ok(mut guard) = unsafe { &*session }.file_offer_slot.lock() {
        *guard = Some((callback, UserData(user_data)));
        0
    } else {
        -2
    };
    // kayıt öncesi gelen offer'lar haritada bekliyor olabilir — yeniden bildir
    let session_ref = unsafe { &*session };
    if let Ok(offers) = session_ref.pending_offers.lock() {
        for (transfer_id, offer) in offers.iter() {
            if let Ok(cname) = std::ffi::CString::new(offer.name.clone()) {
                callback(user_data, *transfer_id, cname.as_ptr(), offer.size);
            }
        }
    }
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_set_file_recv_progress_callback` requires a valid session handle.
/// Alım ilerlemesi callback'i: (user_data, transfer_id, alınan bayt, toplam bayt, durum) —
/// durum 0=devam, 1=tamamlandı, -1=hata, -2=iptal. Kayıt zamanlamasından bağımsız:
/// slot forwarding sayesinde geç kayıtta bile sonraki bildirimler ulaşır.
pub unsafe extern "C" fn riflo_session_set_file_recv_progress_callback(
    session: *mut RifloSession,
    callback: Option<RecvProgressCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let session_ref = unsafe { &*session };
    let Ok(mut guard) = session_ref.recv_progress_slot.lock() else {
        return -2;
    };
    *guard = callback.map(|cb| (cb, UserData(user_data)));
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_file_accept` requires a valid session handle and null-terminated path.
pub unsafe extern "C" fn riflo_session_file_accept(
    session: *mut RifloSession,
    transfer_id: u32,
    dest_path: *const c_char,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let Some(path_text) = (unsafe { c_str(dest_path) }) else {
        return -1;
    };
    let offer = {
        let Ok(mut guard) = unsafe { &*session }.pending_offers.lock() else {
            return -2;
        };
        guard.remove(&transfer_id)
    };
    let Some(offer) = offer else {
        return -4;
    };
    let accepted = block_on_anywhere(offer.accept(std::path::PathBuf::from(path_text)));
    if accepted { 0 } else { -3 }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_file_reject` requires a valid session handle.
pub unsafe extern "C" fn riflo_session_file_reject(
    session: *mut RifloSession,
    transfer_id: u32,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let offer = {
        let Ok(mut guard) = unsafe { &*session }.pending_offers.lock() else {
            return -2;
        };
        guard.remove(&transfer_id)
    };
    let Some(offer) = offer else {
        return -4;
    };
    let rejected = block_on_anywhere(offer.reject());
    if rejected { 0 } else { -3 }
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_send_file` requires a valid session handle and null-terminated path.
/// Transfer arka planda yürür; progress/done callback'leri runtime thread'inden çağrılır.
pub unsafe extern "C" fn riflo_session_send_file(
    session: *mut RifloSession,
    path: *const c_char,
    progress_callback: Option<FileProgressCallbackFfi>,
    done_callback: Option<FileDoneCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let Some(path_text) = (unsafe { c_str(path) }) else {
        return -1;
    };
    let connection = {
        let guard = unsafe { &*session }.kind.lock();
        let Ok(guard) = guard else { return -2 };
        match guard.as_ref() {
            Some(SessionKind::Host(host)) => host.connection().clone(),
            Some(SessionKind::Client(client)) => client.connection().clone(),
            None => return -4,
        }
    };
    let user_data = UserData(user_data);
    let gate = Arc::clone(&unsafe { &*session }.callback_gate);
    static TRANSFER_COUNTER: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(1);
    let transfer_id = TRANSFER_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let pathbuf = std::path::PathBuf::from(path_text);
    runtime().spawn(async move {
        let progress: Option<riflo_net::ProgressCallback> = progress_callback.map(|callback| {
            let progress_gate = Arc::clone(&gate);
            Arc::new(move |done: u64, total: u64| {
                invoke_ffi(&progress_gate, || callback(user_data.ptr(), done, total));
            }) as riflo_net::ProgressCallback
        });
        let result = riflo_net::send_file(
            &connection,
            &pathbuf,
            transfer_id,
            riflo_net::DEFAULT_RATE_LIMIT_BYTES_PER_SEC,
            progress,
        )
        .await;
        if let Some(done_callback) = done_callback {
            let status = if result.is_ok() { 0 } else { -3 };
            invoke_ffi(&gate, || done_callback(user_data.ptr(), status));
        }
    });
    0
}

fn session_connection(session: *mut RifloSession) -> Option<riflo_net::RifloConnection> {
    let guard = unsafe { &*session }.kind.lock().ok()?;
    match guard.as_ref()? {
        SessionKind::Host(host) => Some(host.connection().clone()),
        SessionKind::Client(client) => Some(client.connection().clone()),
    }
}

#[unsafe(no_mangle)]
/// # Safety
/// `path` null ile biter. Girdiler callback bitene kadar geçerlidir.
pub unsafe extern "C" fn riflo_session_list_dir(
    session: *mut RifloSession,
    path: *const c_char,
    entry_callback: Option<DirEntryCallbackFfi>,
    done_callback: Option<FileDoneCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let Some(path_text) = (unsafe { c_str(path) }) else {
        return -1;
    };
    let Some(connection) = session_connection(session) else {
        return -4;
    };
    let user_data = UserData(user_data);
    let path_owned = path_text.to_string();
    let gate = Arc::clone(&unsafe { &*session }.callback_gate);
    runtime().spawn(async move {
        let listed = riflo_net::request_directory(&connection, &path_owned).await;
        let status = if listed.is_ok() { 0 } else { -3 };
        if let Ok((canon, entries)) = listed {
            if let (Some(callback), Ok(path_c)) = (entry_callback, std::ffi::CString::new(canon)) {
                invoke_ffi(&gate, || callback(user_data.ptr(), path_c.as_ptr(), 2, 0));
            }
            if let Some(callback) = entry_callback {
                for entry in entries {
                    let Ok(name) = std::ffi::CString::new(entry.name) else {
                        continue;
                    };
                    invoke_ffi(&gate, || {
                        callback(
                            user_data.ptr(),
                            name.as_ptr(),
                            u8::from(entry.is_dir),
                            entry.size,
                        )
                    });
                }
            }
        }
        if let Some(done_callback) = done_callback {
            invoke_ffi(&gate, || done_callback(user_data.ptr(), status));
        }
    });
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `path` null ile biter. Host dosyayı ayrı bir aktarımla geri gönderir.
pub unsafe extern "C" fn riflo_session_pull_file(
    session: *mut RifloSession,
    path: *const c_char,
    done_callback: Option<FileDoneCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let Some(path_text) = (unsafe { c_str(path) }) else {
        return -1;
    };
    let Some(connection) = session_connection(session) else {
        return -4;
    };
    let user_data = UserData(user_data);
    let path_owned = path_text.to_string();
    let gate = Arc::clone(&unsafe { &*session }.callback_gate);
    runtime().spawn(async move {
        let status = if riflo_net::request_pull(&connection, &path_owned).await.is_ok() {
            0
        } else {
            -3
        };
        if let Some(done_callback) = done_callback {
            invoke_ffi(&gate, || done_callback(user_data.ptr(), status));
        }
    });
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `path` ve `directory` null ile biter.
pub unsafe extern "C" fn riflo_session_send_file_into(
    session: *mut RifloSession,
    path: *const c_char,
    directory: *const c_char,
    progress_callback: Option<FileProgressCallbackFfi>,
    done_callback: Option<FileDoneCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let Some(path_text) = (unsafe { c_str(path) }) else {
        return -1;
    };
    let Some(directory_text) = (unsafe { c_str(directory) }) else {
        return -1;
    };
    let Some(connection) = session_connection(session) else {
        return -4;
    };
    let user_data = UserData(user_data);
    let gate = Arc::clone(&unsafe { &*session }.callback_gate);
    let pathbuf = std::path::PathBuf::from(path_text);
    let directory_owned = directory_text.to_string();
    let transfer_id = {
        static TRANSFER_COUNTER: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(1);
        TRANSFER_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    };
    runtime().spawn(async move {
        let progress: Option<riflo_net::ProgressCallback> = progress_callback.map(|callback| {
            let progress_gate = Arc::clone(&gate);
            Arc::new(move |done: u64, total: u64| {
                invoke_ffi(&progress_gate, || callback(user_data.ptr(), done, total));
            }) as riflo_net::ProgressCallback
        });
        let result = riflo_net::send_file_into(
            &connection,
            &pathbuf,
            &directory_owned,
            transfer_id,
            riflo_net::DEFAULT_RATE_LIMIT_BYTES_PER_SEC,
            progress,
        )
        .await;
        if let Some(done_callback) = done_callback {
            invoke_ffi(&gate, || {
                done_callback(user_data.ptr(), if result.is_ok() { 0 } else { -3 })
            });
        }
    });
    0
}

#[unsafe(no_mangle)]
/// # Safety
/// `riflo_session_host_clock_offset_ns` requires a valid session handle; out pointer writable.
/// Döndürülen ofset ile host_now ≈ client_now + offset — cam-to-cam gecikme ölçümünde kullanılır.
pub unsafe extern "C" fn riflo_session_host_clock_offset_ns(
    session: *mut RifloSession,
    out_offset_ns: *mut i64,
) -> i32 {
    if session.is_null() || out_offset_ns.is_null() {
        return -1;
    }
    match unsafe { &*session }.dispatcher.host_clock_offset_ns() {
        Some(offset) => {
            unsafe { *out_offset_ns = offset };
            0
        }
        None => -4,
    }
}

#[unsafe(no_mangle)]
/// Makine-geneli monotonik saat, nanosaniye — wire timestamp domain'i ile aynı.
/// # Safety
/// Herhangi bir thread'den çağrılabilir.
pub unsafe extern "C" fn riflo_monotonic_time_ns() -> u64 {
    riflo_net::monotonic_time_ns()
}

#[unsafe(no_mangle)]
/// Host: monitör seçim callback'i kaydeder.
/// # Safety
/// `riflo_session_set_monitor_select_callback` requires valid non-null handles obtained from the corresponding create function.
pub unsafe extern "C" fn riflo_session_set_monitor_select_callback(
    session: *mut RifloSession,
    callback: Option<MonitorSelectCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    if let Ok(mut guard) = unsafe { &(*session) }.monitor_select_slot.lock() {
        *guard = callback.map(|cb| (cb, UserData(user_data)));
        0
    } else {
        -2
    }
}

#[unsafe(no_mangle)]
/// Client: monitör listesi callback'i kaydeder.
/// # Safety
/// `riflo_session_set_monitor_list_callback` requires valid non-null handles obtained from the corresponding create function.
pub unsafe extern "C" fn riflo_session_set_monitor_list_callback(
    session: *mut RifloSession,
    callback: Option<MonitorListCallbackFfi>,
    user_data: *mut core::ffi::c_void,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    if let Ok(mut guard) = unsafe { &(*session) }.monitor_list_slot.lock() {
        *guard = callback.map(|cb| (cb, UserData(user_data)));
        0
    } else {
        -2
    }
}

#[unsafe(no_mangle)]
/// Client: monitör seçimi gönderir.
/// # Safety
/// `riflo_session_select_monitor` requires valid non-null handles obtained from the corresponding create function.
pub unsafe extern "C" fn riflo_session_select_monitor(
    session: *mut RifloSession,
    monitor_id: u8,
) -> i32 {
    if session.is_null() {
        return -1;
    }
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Client(client)) => runtime()
            .block_on(client.select_monitor(monitor_id))
            .map(|()| 0)
            .unwrap_or(-3),
        _ => -4,
    }
}

#[unsafe(no_mangle)]
/// Host: monitör listesini client'a gönderir.
/// # Safety
/// `riflo_host_session_send_monitors` requires valid non-null handles; monitors pointer must be readable for count elements.
pub unsafe extern "C" fn riflo_host_session_send_monitors(
    session: *mut RifloSession,
    monitors: *const RifloMonitorInfo,
    count: usize,
) -> i32 {
    if session.is_null() || (monitors.is_null() && count > 0) {
        return -1;
    }
    let list: Vec<riflo_protocol::MonitorInfo> =
        unsafe { std::slice::from_raw_parts(monitors, count) }
            .iter()
            .map(|m| riflo_protocol::MonitorInfo {
                monitor_id: m.monitor_id,
                width: m.width,
                height: m.height,
                refresh_mhz: m.refresh_mhz,
                scale_x100: m.scale_x100,
                position_x: m.position_x,
                position_y: m.position_y,
                primary: m.primary != 0,
            })
            .collect();
    let guard = match unsafe { (*session).kind.lock() } {
        Ok(guard) => guard,
        Err(_) => return -2,
    };
    match guard.as_ref() {
        Some(SessionKind::Host(host)) => runtime()
            .block_on(
                host.send_control(riflo_protocol::ControlMessage::MonitorList { monitors: list }),
            )
            .map(|()| 0)
            .unwrap_or(-3),
        _ => -4,
    }
}

/// SECURITY.md §12 Wake-on-LAN — subnet broadcast adresine Magic Packet gönderir.
/// Başarı yalnızca "paket gönderildi" anlamına gelir; cihazın uyandığı garanti edilemez.
/// # Safety
/// `mac_hex` ve `broadcast_ipv4` null-terminated UTF-8 olmalı; mac 12 hex karakter.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn riflo_wol_send(mac_hex: *const c_char, broadcast_ipv4: *const c_char) -> i32 {
    if mac_hex.is_null() || broadcast_ipv4.is_null() {
        return -1;
    }
    let hex = unsafe { c_str(mac_hex) }.unwrap_or("");
    if hex.len() != 12 {
        return -4;
    }
    let mut mac = [0u8; 6];
    for (index, byte) in mac.iter_mut().enumerate() {
        match u8::from_str_radix(&hex[index * 2..index * 2 + 2], 16) {
            Ok(value) => *byte = value,
            Err(_) => return -4,
        }
    }
    let broadcast_text = unsafe { c_str(broadcast_ipv4) }.unwrap_or("");
    let Ok(ip) = broadcast_text.parse::<std::net::Ipv4Addr>() else {
        return -5;
    };
    // genel internet broadcast'i spec gereği reddedilir
    if ip == std::net::Ipv4Addr::new(255, 255, 255, 255) || ip.octets()[3] != 255 {
        return -6;
    }
    let addr = std::net::SocketAddr::new(std::net::IpAddr::V4(ip), riflo_net::WOL_DEFAULT_PORT);
    match block_on_anywhere(riflo_net::send_wake_on_lan(&mac, addr)) {
        Ok(()) => 0,
        Err(_) => -3,
    }
}

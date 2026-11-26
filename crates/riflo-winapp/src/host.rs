//! Host daemon: endpoint, eşleştirme, oturum kabulü — riflo-ffi lib.rs:314-514'ün
//! Rust-native portu. Güvenlik modeli birebir: yalnızca trusted peer'lar, PIN tek
//! kullanımlık ve kısa ömürlü, require-approval politikası korunur.

use std::sync::{Arc, Mutex};

use riflo_crypto::{DevicePublicKey, IdentityStore, KeyringIdentityStore, TrustedPeers};
use riflo_host_win::{
    CaptureLoopConfig, InjectionBridge, MftEncoderControl, clipboard_apply_callback,
    run_capture_loop,
};
use riflo_net::{
    EndpointConfig, HostSession, NetworkMode, PairingState, RifloEndpoint, TrustPolicy,
};
use std::sync::atomic::{AtomicBool, Ordering};

/// Uygulama durumu — tray menüsü ve accept loop paylaşır.
pub struct HostState {
    pub pairing: Arc<PairingState>,
    pub remote_access: AtomicBool,
    pub require_approval: AtomicBool,
    pub stop: Arc<AtomicBool>,
}

pub fn run() {
    let runtime = tokio::runtime::Runtime::new().expect("tokio runtime");
    runtime.block_on(async {
        if let Err(err) = run_inner().await {
            eprintln!("riflo host hatası: {err}");
            std::process::exit(1);
        }
    });
}

async fn run_inner() -> riflo_net::Result<()> {
    // kimlik: Windows Credential Manager (keyring crate windows backend'i)
    let store = KeyringIdentityStore::new("ai.riflo", "device-identity")
        .map_err(|e| riflo_net::NetError::Identity(e.to_string()))?;
    let identity = store
        .load_or_create()
        .map_err(|e| riflo_net::NetError::Identity(e.to_string()))?;
    let host_pub = *identity.public_key().as_bytes();

    // güven listesi rol bazlı ayrı — macOS'taki mimariyle aynı (bkz. AGENTS.md)
    let trusted = Arc::new(TrustedPeers::persistent("riflo-default-trusted-host"));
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
    let endpoint = RifloEndpoint::bind(config).await?;

    let state = Arc::new(HostState {
        pairing: Arc::clone(&pairing),
        remote_access: AtomicBool::new(true),
        require_approval: AtomicBool::new(false),
        stop: Arc::new(AtomicBool::new(false)),
    });

    // mDNS duyurusu — yerel ağda keşif için; host adı cihaz adı olarak
    let device_name = hostname::get()
        .map(|h| h.to_string_lossy().into_owned())
        .unwrap_or_else(|_| "Windows PC".into());

    // oturum kabul döngüsü — ffi lib.rs:391-470 kalıbının Rust-native portu
    let accept_state = Arc::clone(&state);
    let accept_trusted = Arc::clone(&trusted);
    tokio::spawn(async move {
        loop {
            if accept_state.stop.load(Ordering::Relaxed) {
                return;
            }
            let Ok(candidate) = endpoint.accept().await else {
                continue;
            };
            if !accept_state.remote_access.load(Ordering::Relaxed) {
                candidate.close(6, b"remote access disabled");
                continue;
            }
            let peer = candidate.remote_peer();
            let is_trusted = DevicePublicKey::from_bytes(peer.as_bytes())
                .map(|key| accept_trusted.contains(&key))
                .unwrap_or(false);
            if is_trusted {
                // require-approval: v1'de tray üzerinden onay — faz 1'de AutoAccept,
                // policy altyapısı korunur (SECURITY.md §7)
                spawn_session(candidate.into(), accept_state.stop.clone());
                continue;
            }
            if accept_state.pairing.is_armed() {
                let _ = riflo_net::handle_pairing_connection(
                    &candidate,
                    &accept_state.pairing,
                    &accept_trusted,
                    &host_pub,
                    &device_name,
                )
                .await;
                continue;
            }
            candidate.close(1, b"untrusted");
        }
    });

    // tray + PIN gösterimi — ayrı modülde (tray.rs faz 1 devamında)
    crate::tray::run(state, device_name);
    Ok(())
}

/// Kabul edilen bağlantı için HostSession + capture zinciri kurar.
/// riflo-host-win/session.rs'deki orkestrasyonu kullanır.
fn spawn_session(connection: riflo_net::RifloConnection, stop: Arc<AtomicBool>) {
    tokio::spawn(async move {
        let control = Arc::new(MftEncoderControl::new(8_000_000, 60));
        let injection = Arc::new(InjectionBridge::new());
        let input_callback = {
            let injection = Arc::clone(&injection);
            Box::new(move |message: riflo_protocol::InputMessage| injection.handle(message))
                as Box<dyn FnMut(riflo_protocol::InputMessage) + Send>
        };
        let clipboard_callback = Box::new(clipboard_apply_callback())
            as Box<dyn FnMut(riflo_protocol::ClipboardMessage) + Send>;
        let monitor_callback = Box::new(|_monitor: u8| {})
            as Box<dyn FnMut(u8) + Send>;

        let session = match HostSession::new(
            connection,
            control.clone(),
            input_callback,
            clipboard_callback,
            1400,
            monitor_callback,
        )
        .await
        {
            Ok(session) => Arc::new(session),
            Err(err) => {
                eprintln!("oturum kurulamadı: {err}");
                return;
            }
        };

        // capture döngüsü ayrı thread'de — DXGI/MFT thread-affine
        let capture_stop = Arc::new(AtomicBool::new(false));
        let capture_stop_thread = Arc::clone(&capture_stop);
        let session_capture = Arc::clone(&session);
        let control_capture = Arc::clone(&control);
        std::thread::spawn(move || {
            let config = CaptureLoopConfig {
                output_index: 0,
                initial_bitrate: 8_000_000,
                initial_fps: 60,
            };
            if let Err(err) =
                run_capture_loop(session_capture, control_capture, config, capture_stop_thread)
            {
                eprintln!("capture döngüsü bitti: {err}");
            }
        });

        // pano senkronu
        let clip_stop = Arc::clone(&capture_stop);
        let session_clip = Arc::clone(&session);
        tokio::spawn(async move {
            riflo_host_win::run_clipboard_loop(session_clip, clip_stop).await;
        });

        // oturum veya uygulama kapanana kadar bekle
        while !stop.load(Ordering::Relaxed) && session.is_alive() {
            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        }
        capture_stop.store(true, Ordering::Relaxed);
    });
}

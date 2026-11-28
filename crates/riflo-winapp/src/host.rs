//! Host daemon: endpoint, eşleştirme, oturum kabulü — riflo-ffi lib.rs:314-514'ün
//! Rust-native portu. Güvenlik modeli birebir: yalnızca trusted peer'lar, PIN tek
//! kullanımlık ve kısa ömürlü, require-approval politikası korunur.

use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use riflo_crypto::{DevicePublicKey, IdentityStore, KeyringIdentityStore, TrustedPeers};
use riflo_host_win::{
    InjectionBridge, clipboard_apply_callback,
    run_capture_loop,
};
use riflo_net::{
    EncoderControl, EndpointConfig, HostSession, NetworkMode, PairingState, RifloEndpoint,
    TrustPolicy,
};

/// varsayılan medya hedefleri — ABR bunları telemetriyle aşağı çekebilir
const INITIAL_BITRATE: u32 = 8_000_000;
const INITIAL_FPS: u16 = 60;
/// kullanıcı onayı bekleme sınırı — macOS host ile aynı (SECURITY.md §7)
const APPROVAL_TIMEOUT_SECS: u64 = 30;

/// Uygulama durumu — tray menüsü ve accept loop paylaşır.
pub struct HostState {
    pub pairing: Arc<PairingState>,
    pub remote_access: AtomicBool,
    pub require_approval: AtomicBool,
    pub stop: Arc<AtomicBool>,
    /// canlı oturumların kapatma bayrakları — liste uzunluğu aktif oturum sayısı;
    /// "tüm bağlantıları kes" hepsini set eder
    pub sessions: Mutex<Vec<Arc<AtomicBool>>>,
    /// P4-22 paylaşılan pipeline: tek capture+encoder tüm oturumlara yayın yapar.
    /// Zayıf kayıt — oturum Arc'leri düşünce kayıt kendiliğinden ölür.
    pub media_sessions: Arc<Mutex<Vec<std::sync::Weak<riflo_net::HostSession>>>>,
    pub encoder_control: Arc<riflo_host_win::MftEncoderControl>,
    /// son arm edilen PIN + zamanı — geçerliliği bitmeden tekrar basılırsa aynı kod gösterilir
    pub pin_cache: Mutex<Option<(String, std::time::Instant)>>,
    /// istemcinin seçtiği monitör — capture döngüsü okur
    pub active_output: Arc<AtomicU32>,
    /// gizlilik modu: oturum varken yerel ekran karartılır
    pub privacy_shield: AtomicBool,
    /// QR payload için: kendi peer id'miz ve endpoint portu
    pub self_peer_id: String,
    pub self_udp_port: u16,
    /// session ack (Hello) ile client'a ilan edilen cihaz adı
    pub device_name: String,
}

impl HostState {
    pub fn active_session_count(&self) -> usize {
        self.sessions.lock().map(|s| s.len()).unwrap_or(0)
    }

    pub fn terminate_all_sessions(&self) {
        if let Ok(sessions) = self.sessions.lock() {
            for flag in sessions.iter() {
                flag.store(true, Ordering::Relaxed);
            }
        }
    }
}

/// UI ile paylasilan daemon durumu — run_inner kurulunca dolar.
pub static HOST_STATE: std::sync::OnceLock<Arc<HostState>> = std::sync::OnceLock::new();

pub fn run() {
    crate::autostart::init();
    let runtime = tokio::runtime::Runtime::new().expect("tokio runtime");
    runtime.block_on(async {
        if let Err(err) = run_inner().await {
            eprintln!("riflo host hatası: {err}");
            std::process::exit(1);
        }
    });
}

async fn run_inner() -> Result<(), Box<dyn std::error::Error>> {
    // kimlik: Windows Credential Manager (keyring crate windows backend'i)
    let identity = crate::identity::load_identity()?;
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

    // yalnizca yerel ag ayari — degisiklik yeniden baslatmada gecerli (macos parity)
    let mode = if crate::settings::get_bool("lan_only", false) {
        NetworkMode::LanOnly
    } else {
        NetworkMode::Internet
    };
    let config = EndpointConfig::new(identity.clone(), mode, policy);
    let config = EndpointConfig {
        relay_url: std::env::var("RIFLO_RELAY_URL").ok().filter(|v| !v.is_empty()),
        ..config
    };
    let endpoint = RifloEndpoint::bind(config).await?;

    // yerel ağ duyurusu — aynı ağdaki istemciler cihazı görsün; WoL MAC'i faz 2'de
    // advertiser drop'da duyuruyu durdurur — run_inner tray loop'tan hiç çıkmadığı için yaşar
    let device_name =
        std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows PC".into());
    let _advertiser = endpoint.primary_udp_port().and_then(|port| {
        riflo_net::MdnsPorts::single(port).ok().and_then(|ports| {
            riflo_net::MdnsAdvertiser::start(endpoint.local_peer(), ports, &device_name, None).ok()
        })
    });

    let state = Arc::new(HostState {
        pairing: Arc::clone(&pairing),
        remote_access: AtomicBool::new(true),
        require_approval: AtomicBool::new(false),
        stop: Arc::new(AtomicBool::new(false)),
        sessions: Mutex::new(Vec::new()),
        media_sessions: Arc::new(Mutex::new(Vec::new())),
        encoder_control: Arc::new(riflo_host_win::MftEncoderControl::new(INITIAL_BITRATE, INITIAL_FPS)),
        active_output: Arc::new(AtomicU32::new(0)),
        privacy_shield: AtomicBool::new(crate::settings::get_bool("privacy_shield", false)),
        pin_cache: Mutex::new(None),
        self_peer_id: endpoint.local_peer().to_string(),
        self_udp_port: endpoint.primary_udp_port().unwrap_or(0),
        device_name: device_name.clone(),
    });

    let _ = HOST_STATE.set(Arc::clone(&state));

    // P4-22: paylaşılan capture+encoder pipeline'ı uygulama ömrünce tek çalışır —
    // oturum yoksa acquire atlanır, yayın kayıt dolunca kendiliğinden başlar
    {
        let media = Arc::clone(&state.media_sessions);
        let media_output = Arc::clone(&state.active_output);
        let control = Arc::clone(&state.encoder_control);
        let capture_stop = Arc::clone(&state.stop);
        std::thread::spawn(move || {
            // supervisor: DXGI/MFT kurulumu geçici olarak başarısız olabilir (GPU
            // yeniden yapılanması, oturum geçişi) — pipeline ölümcül hata sonrası
            // yeniden kurulur, yoksa ilk hatada video kalıcı olarak ölürdü
            while !capture_stop.load(Ordering::Relaxed) {
                let config = riflo_host_win::CaptureLoopConfig {
                    output_index: 0,
                    initial_bitrate: INITIAL_BITRATE,
                    initial_fps: INITIAL_FPS,
                    active_output: Arc::clone(&media_output),
                };
                if let Err(err) = riflo_host_win::run_capture_loop(
                    Arc::clone(&media),
                    Arc::clone(&control),
                    config,
                    Arc::clone(&capture_stop),
                ) {
                    crate::shared::uilog(&format!("host: capture dongusu bitti, yeniden: {err}"));
                    std::thread::sleep(std::time::Duration::from_secs(2));
                }
            }
        });
    }

    // sistem sesi akışı: loopback capture → tüm oturumlara fan-out.
    // video pipeline'ından bağımsız thread — ses hatası görüntüyü etkilemez
    {
        let media = Arc::clone(&state.media_sessions);
        let audio_stop = Arc::clone(&state.stop);
        std::thread::spawn(move || {
            struct SendCapture(riflo_host_win::WasapiLoopbackCapture);
            // WASAPI loopback client'i free-threaded COM nesnesidir; okuma tek
            // thread'den seri yapılır
            unsafe impl Send for SendCapture {}
            let capture = match riflo_host_win::WasapiLoopbackCapture::new() {
                Ok(c) => SendCapture(c),
                Err(err) => {
                    crate::shared::uilog(&format!("host: sistem sesi yakalama acilamadi: {err}"));
                    return;
                }
            };
            while !audio_stop.load(Ordering::Relaxed) {
                let targets: Vec<Arc<HostSession>> = {
                    match media.lock() {
                        Ok(guard) => guard.iter().filter_map(std::sync::Weak::upgrade).collect(),
                        Err(_) => Vec::new(),
                    }
                };
                if targets.is_empty() {
                    std::thread::sleep(std::time::Duration::from_millis(200));
                    continue;
                }
                match capture.0.read_pending() {
                    Ok(pcm) if !pcm.is_empty() => {
                        for target in &targets {
                            let _ = target.send_audio_pcm(&pcm);
                        }
                        std::thread::sleep(std::time::Duration::from_millis(5));
                    }
                    Ok(_) => std::thread::sleep(std::time::Duration::from_millis(10)),
                    Err(_) => std::thread::sleep(std::time::Duration::from_millis(100)),
                }
            }
        });
    }

    // imleç konumu akışı: istemci uzak imleci kendi üzerinde çizebilsin —
    // tracker değişimleri poll eder, tüm oturumlara fan-out yapılır
    {
        let media = Arc::clone(&state.media_sessions);
        let cursor_stop = Arc::clone(&state.stop);
        // poll zaten non-blocking — döngü tokio task'i olarak çalışır, stream
        // yazımları aynı task'te seri await edilir (task patlaması yok)
        tokio::spawn(async move {
            let mut tracker = riflo_host_win::CursorTracker::new();
            let mut shape_capture = riflo_host_win::CursorShapeCapture::new();
            while !cursor_stop.load(Ordering::Relaxed) {
                let targets: Vec<Arc<HostSession>> = match media.lock() {
                    Ok(guard) => guard.iter().filter_map(std::sync::Weak::upgrade).collect(),
                    Err(_) => Vec::new(),
                };
                // shape degisimi: once bitmap sonra ref — client cache miss yasamaz.
                // windows'ta GDI cagrilari yalnizca interactive winstation'da anlamli;
                // ssh session'inda GetCursorInfo fail eder, zararsiz None doner.
                // targets bosken POLL ETME: extract connect'ten once last_cursor'u
                // guncellerse client hic shape alamaz (degisim-tetikli gonderim)
                if !targets.is_empty()
                    && let Some(shape) = shape_capture.poll()
                {
                    let hash = shape.hash;
                    for target in &targets {
                        let _bitmap_result = target
                            .send_cursor_update(riflo_protocol::InputMessage::CursorBitmap {
                                hash,
                                hotspot_x: shape.hotspot_x,
                                hotspot_y: shape.hotspot_y,
                                width: shape.width,
                                height: shape.height,
                                rgba: shape.rgba.clone(),
                            })
                            .await;
                        let _ref_result = target
                            .send_cursor_update(riflo_protocol::InputMessage::CursorShapeRef { hash })
                            .await;
                    }
                }
                if let Some((x, y)) = tracker.poll_normalized() {
                    for target in &targets {
                        let _ = target
                            .send_cursor_update(riflo_protocol::InputMessage::CursorPosition { x, y })
                            .await;
                    }
                }
                tokio::time::sleep(std::time::Duration::from_millis(8)).await;
            }
        });
    }

    // oturum kabul döngüsü — ffi lib.rs:391-470 kalıbının Rust-native portu
    let accept_state = Arc::clone(&state);
    let accept_trusted = Arc::clone(&trusted);
    let accept_name = device_name.clone();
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
            let trusted_key = DevicePublicKey::from_bytes(peer.as_bytes()).ok();
            let is_trusted = trusted_key
                .as_ref()
                .map(|key| accept_trusted.contains(key))
                .unwrap_or(false);
            // accept observability: trust kararının gerekçeleri her bağlantıda izlenebilir —
            // "bağlanamıyor" teşhisinde uilog tek güvenilir kaynak (ssh/winstation tuzağı)
            crate::shared::uilog(&format!(
                "host: baglanti {} trusted={} armed={}",
                hex_prefix(peer.as_bytes()),
                is_trusted,
                accept_state.pairing.is_armed()
            ));
            if is_trusted {
                // zehirli/bayat conn'leri atla — ffi riflo_host_accept ile aynı süzgeç
                if candidate.is_closed() {
                    continue;
                }
                // ters asimetri: host client'i trusted biliyor ama client host'u
                // unutmus — pairing niyetiyle gelmis olabilir. ilk stream kind'ina
                // bak; Pairing ise pairing akisina, degilse pushback ile session'a.
                // ffi accept loop ile ayni mantik (lib.rs is_trusted branch'i).
                let probe = tokio::time::timeout(
                    std::time::Duration::from_millis(2000),
                    candidate.accept_bi_stream(),
                )
                .await;
                match &probe {
                    Ok(Ok((kind, _, _))) => {
                        crate::shared::uilog(&format!("host: probe stream kind={kind:?}"))
                    }
                    Ok(Err(err)) => {
                        crate::shared::uilog(&format!("host: probe stream hatasi: {err}"))
                    }
                    Err(_) => crate::shared::uilog("host: probe stream timeout (2sn)"),
                }
                if let Ok(Ok((kind, send, recv))) = probe {
                    if kind == riflo_protocol::StreamKind::Pairing {
                        // armed degilse verify_pairing reject doner — dogru davranis
                        let paired = riflo_net::handle_pairing_stream(
                            &candidate,
                            &accept_state.pairing,
                            &accept_trusted,
                            &host_pub,
                            &accept_name,
                            send,
                            recv,
                        )
                        .await;
                        crate::shared::uilog(&format!(
                            "host: trusted-peer pairing akisi sonuc={paired:?}"
                        ));
                        continue;
                    }
                    candidate.pushback_bi_stream(kind, send, recv).await;
                }
                if accept_state.require_approval.load(Ordering::Relaxed) {
                    // SECURITY.md §7: bağlanan cihazın kayıtlı adı varsa diyalogda göster
                    let label = trusted_key
                        .as_ref()
                        .and_then(|key| {
                            accept_trusted.records().ok()?.into_iter().find_map(|r| {
                                (r.public_key == *key).then(|| r.metadata.name.clone())
                            })
                        })
                        .filter(|name| !name.is_empty())
                        .unwrap_or_else(|| hex_prefix(peer.as_bytes()));
                    if !approval_prompt(&label).await {
                        candidate.close(5, b"connection rejected by user");
                        continue;
                    }
                }
                spawn_session(candidate, Arc::clone(&accept_state));
                continue;
            }
            if accept_state.pairing.is_armed() {
                let paired = riflo_net::handle_pairing_connection(
                    &candidate,
                    &accept_state.pairing,
                    &accept_trusted,
                    &host_pub,
                    &accept_name,
                )
                .await
                .unwrap_or(false);
                crate::shared::uilog(&format!("host: untrusted pairing akisi sonuc={paired}"));
                if !paired {
                    // asimetrik trust: client trusted sanıp normal connect açmış —
                    // ayırt edilebilir close, client self-heal edebilsin
                    crate::shared::uilog(&format!(
                        "host: untrusted close gonderiliyor {}",
                        hex_prefix(peer.as_bytes())
                    ));
                    candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
                }
                continue;
            }
            crate::shared::uilog(&format!(
                "host: untrusted close gonderiliyor (armed degil) {}",
                hex_prefix(peer.as_bytes())
            ));
            candidate.close(riflo_net::CONNECTION_CLOSE_AUTH_FAILURE, b"untrusted peer");
        }
    });

    // tray mesaj pompası ana thread'i hiç bırakmaz; çıkış tray menüsünden process::exit ile
    crate::tray::run(state, device_name);
}

fn hex_prefix(bytes: &[u8]) -> String {
    bytes.iter().take(4).map(|b| format!("{b:02x}")).collect()
}

/// Onay diyaloğu — MessageBox kendi thread'inde bloklar, accept loop oneshot ile bekler.
/// Zaman aşımı ya da "Hayır" ret sayılır; sessizce kabul ASLA olmaz.
async fn approval_prompt(peer_label: &str) -> bool {
    let (tx, rx) = tokio::sync::oneshot::channel();
    let label = peer_label.to_owned();
    std::thread::spawn(move || {
        let approved = crate::tray::ask_approval_messagebox(&label);
        let _ = tx.send(approved);
    });
    matches!(
        tokio::time::timeout(std::time::Duration::from_secs(APPROVAL_TIMEOUT_SECS), rx).await,
        Ok(Ok(true))
    )
}

/// Kabul edilen bağlantı için HostSession + capture zinciri kurar.
/// riflo-host-win/session.rs'deki orkestrasyonu kullanır.
fn spawn_session(connection: riflo_net::RifloConnection, state: Arc<HostState>) {
    crate::shared::uilog("host: spawn_session girildi");
    let session_stop = Arc::new(AtomicBool::new(false));
    if let Ok(mut sessions) = state.sessions.lock() {
        sessions.push(Arc::clone(&session_stop));
    }
    tokio::spawn(async move {
        let control = Arc::clone(&state.encoder_control);
        // encoder control atomic'i process-global ama ABR controller oturum-bazlı ve
        // fps/bitrate yazımı yalnızca tier TRANSITION'larında üretiliyor — önceki
        // oturumda degrade olmuş hedefler sağlıklı yeni oturumda asla yukarı
        // düzeltilmiyor, 30fps/düşük bitrate process ömrünce zehirleniyordu.
        // Her oturum baseline'dan başlar; indirgeme yalnızca kendi oturumunun
        // ölçtüğü telemetriyle ve oturum ömrünce sınırlı kalır. Koşulsuz reset
        // bilinçli: kaba kopan oturumlar QUIC idle-timeout'a kadar zombi yaşar,
        // "canlı oturum var" süzgeci tam da churn/reconnect senaryosunda reseti
        // kaçırırdı. Eşzamanlı ikinci oturumun reseti ilk oturumun adapte
        // hedefini geçici yükseğe çeker — ABR birkaç saniyede geri ölçer,
        // zehirlenme riskinden ucuz bir bedel.
        control.set_target_fps(INITIAL_FPS);
        control.set_target_bitrate(INITIAL_BITRATE);
        let injection = Arc::new(InjectionBridge::new());
        let input_callback = {
            let injection = Arc::clone(&injection);
            // e2e observability: ilk input event'leri loglanir — mac/ios client'tan
            // injection zincirinin uctan uca kaniti ssh/winstation tuzagina dusmeden
            Box::new(move |message: riflo_protocol::InputMessage| {
                static INPUT_LOGGED: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                let n = INPUT_LOGGED.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                if n < 6 {
                    crate::shared::uilog(&format!("host: input #{n} {:?}", std::mem::discriminant(&message)));
                }
                injection.handle(message)
            }) as Box<dyn FnMut(riflo_protocol::InputMessage) + Send>
        };
        let clipboard_callback = Box::new(clipboard_apply_callback())
            as Box<dyn FnMut(riflo_protocol::ClipboardMessage) + Send>;
        let output = Arc::clone(&state.active_output);
        let monitor_callback = Box::new(move |monitor: u8| {
            output.store(u32::from(monitor), Ordering::Relaxed);
        }) as Box<dyn FnMut(u8) + Send>;

        let session = match HostSession::new(
            connection,
            control.clone(),
            input_callback,
            clipboard_callback,
            1100,
            monitor_callback,
            &state.device_name,
        )
        .await
        {
            Ok(session) => {
                crate::shared::uilog("host: oturum kuruldu, hello ack gonderildi");
                Arc::new(session)
            }
            Err(err) => {
                crate::shared::uilog(&format!("host: oturum kurulamadi: {err}"));
                unregister_session(&state, &session_stop);
                return;
            }
        };


        // monitör listesi: client bağlanır bağlanmaz gönderilir (macOS HostController
        // parity'si) — enumeration DXGI capture ile aynı sıralamada, monitor_id
        // capture output_index'iyle eşleşir
        {
            let session_for_monitors = Arc::clone(&session);
            tokio::spawn(async move {
                // client'in monitor-list handler'ini baglamasina zaman tani — mesaj
                // handler yokken duser ve liste hic gelmez (connect sonrasi race).
                // liste idempotent oldugundan birkac deneme zararsiz ve race'i kapatir
                let monitors = riflo_host_win::enumerate_outputs();
                crate::shared::uilog(&format!("host: monitor listesi {} kayit", monitors.len()));
                if !monitors.is_empty() {
                    for deneme in 0..3 {
                        tokio::time::sleep(std::time::Duration::from_millis(400 + deneme * 800)).await;
                        let sent = session_for_monitors
                            .send_control(riflo_protocol::ControlMessage::MonitorList {
                                monitors: monitors.clone(),
                            })
                            .await;
                        crate::shared::uilog(&format!("host: monitor listesi gonderim={} deneme={deneme}", sent.is_ok()));
                        if sent.is_err() {
                            break;
                        }
                    }
                }
            });
        }

        // gelen sohbet mesajları shared state'e yazılır — webui host-chat drawer'inda
        // gosterilir ve kullanici cevap verebilir (macOS host paneli parity'si;
        // MessageBox cevap veremiyordu). pencereyi one getirmek icin SHOW_WINDOW.
        let session_weak = std::sync::Arc::downgrade(&session);
        session.set_chat_callback(Box::new(move |text| {
            let mut guard = match crate::shared::HOST_CHAT.lock() {
                Ok(g) => g,
                Err(_) => return,
            };
            guard.messages.push((false, text));
            if guard.messages.len() > 200 {
                guard.messages.remove(0);
            }
            guard.unread = guard.unread.saturating_add(1);
            guard.session = Some(session_weak.clone());
            crate::shared::SHOW_WINDOW.store(true, std::sync::atomic::Ordering::Relaxed);
        }));

        // uzak dosya gezgini + aktarım: eşleşmiş cihaz listeleyebilir, çekebilir
        // ve Downloads altına bırakabilir (SECURITY.md'deki bilinçli gevşetme —
        // macOS host ile aynı güven modeli)
        {
            let conn = session.connection().clone();
            tokio::spawn(async move {
                let offer: riflo_net::OfferCallback = Arc::new(|incoming| {
                    let dir = std::env::var_os("USERPROFILE")
                        .map(std::path::PathBuf::from)
                        .map(|p| p.join("Downloads"))
                        .unwrap_or_else(|| std::path::PathBuf::from("."));
                    // path traversal korumasi — uzaktan gelen isim leaf'e indirgenir
                    // (macOS FileNames.sanitized parity); aksi halde eslesmis cihaz
                    // ../../ ile dosya sisteminin her yerine yazabilirdi
                    let dest = dir.join(riflo_net::sanitize_file_name(&incoming.name));
                    tokio::spawn(async move {
                        incoming.accept(dest).await;
                    });
                });
                let progress: riflo_net::RecvProgressCallback = Arc::new(|_, _, _, _| {});
                riflo_net::file_accept_loop(conn, offer, progress).await;
            });
        }

        // upstream ses (client mikrofonu): dispatcher + jitter playout — ffi
        // lib.rs:1237-1277 kalıbının portu. dispatcher olmadan datagram'lar
        // hiç okunmuyordu; uzak mic windows host'ta tamamen ölüydü.
        {
            let conn = session.connection().clone();
            let (video_tx, _video_rx) = tokio::sync::mpsc::channel(64);
            let (audio_tx, mut audio_rx) = tokio::sync::mpsc::channel(64);
            // host'ta video datagram anlamsız — rx düşürülür, dropped sayacı zararsız
            drop(_video_rx);
            let _dispatcher = std::sync::Arc::new(riflo_net::DatagramDispatcher::start(conn, video_tx, audio_tx));
            tokio::spawn(async move {
                // dispatcher'ı task'le aynı ömre bağla — oturum kapanınca ikisi de ölür
                let _dispatcher = _dispatcher;
                let Ok(mut player) = riflo_net::AudioPlayer::new(3) else {
                    return;
                };
                struct SendRender(riflo_host_win::WasapiRender);
                unsafe impl Send for SendRender {}
                let mut render = riflo_host_win::WasapiRender::new().ok().map(SendRender);
                if render.is_none() {
                    crate::shared::uilog("host: uzak mic render acilmadi (WASAPI)");
                }
                let started = std::time::Instant::now();
                let mut playout = tokio::time::interval(std::time::Duration::from_millis(20));
                let mut heard = false;
                let mut last_packet = started;
                loop {
                    tokio::select! {
                        datagram = audio_rx.recv() => {
                            let Some(datagram) = datagram else { break };
                            if !heard {
                                crate::shared::uilog("host: uzak mic akisi basladi");
                            }
                            heard = true;
                            last_packet = std::time::Instant::now();
                            let now_us = started.elapsed().as_micros() as i64;
                            let _ = player.insert_datagram(&datagram, now_us);
                        }
                        _ = playout.tick() => {
                            if !heard || last_packet.elapsed() > std::time::Duration::from_secs(1) {
                                continue;
                            }
                            let pcm = player.pop_playout();
                            if pcm.is_empty() {
                                continue;
                            }
                            if let Some(render) = render.as_mut() {
                                if let Err(err) = render.0.write_pcm(pcm) {
                                    static ERR_COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                                    if ERR_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 3 {
                                        crate::shared::uilog(&format!("host: uzak mic write hatasi: {err}"));
                                    }
                                }
                            }
                        }
                    }
                }
            });
        }

        // paylaşılan pipeline'a kaydet — capture loop yayına kendiliğinden başlar
        if let Ok(mut guard) = state.media_sessions.lock() {
            guard.push(Arc::downgrade(&session));
            crate::shared::uilog(&format!("host: media kaydi — {} oturum", guard.len()));
        }
        let session_stop_thread = Arc::clone(&session_stop);

        // pano senkronu oturum bazlı — oturum bitince durur
        let clip_stop = Arc::clone(&session_stop);
        let session_clip = Arc::clone(&session);
        tokio::spawn(async move {
            riflo_host_win::run_clipboard_loop(session_clip, clip_stop).await;
        });

        // oturum, kullanıcı kesintisi veya uygulama kapanana kadar bekle
        loop {
            if state.stop.load(Ordering::Relaxed)
                || session_stop.load(Ordering::Relaxed)
                || session.connection().is_closed()
            {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        }
        // close observability: kapanma nedeni (user rejected / untrusted / ağ) ayırt
        // edilebilir — "bağlantı düştü" teşhisinde close code tek kesin kanıt
        crate::shared::uilog(&format!(
            "host: oturum kapandi — {}",
            session.connection().close_reason_text()
        ));
        session_stop_thread.store(true, Ordering::Relaxed);
        // kayıt weak'i session Arc'leri düşünce ölür; capture loop bir sonraki
        // turda ayıklar — oturum sonunda pipeline'a dokunmak gerekmez
        unregister_session(&state, &session_stop);
    });
}

fn unregister_session(state: &HostState, flag: &Arc<AtomicBool>) {
    if let Ok(mut sessions) = state.sessions.lock() {
        sessions.retain(|s| !Arc::ptr_eq(s, flag));
    }
}

/// WebUI "Eşleştirme kodu göster" — host pairing'i 2 dakikalığına arm eder,
/// üretilen PIN'i döner. Tray kalıbıyla aynı: süre dolmadan tekrar basılırsa aynı kod.
pub fn request_pairing_arm() -> Option<String> {
    let state = HOST_STATE.get()?;
    let mut cache = state.pin_cache.lock().ok()?;
    let fresh = cache
        .as_ref()
        .map(|(_, t)| t.elapsed().as_secs() < 90)
        .unwrap_or(false);
    let pin = if fresh {
        cache.as_ref().unwrap().0.clone()
    } else {
        let pin = state.pairing.arm(120).unwrap_or_else(|_| "------".into());
        *cache = Some((pin.clone(), std::time::Instant::now()));
        pin
    };
    Some(pin)
}

pub fn cancel_pairing_arm() {
    if let Some(state) = HOST_STATE.get() {
        state.pairing.disarm();
        if let Ok(mut cache) = state.pin_cache.lock() {
            *cache = None;
        }
    }
}

//! WebView tabanlı UI — wry (Windows: WebView2, macOS: WKWebView).
//! macOS SwiftUI arayüzünün birebir HTML/CSS/JS replikası assets/webui/ altında.
//! IPC: JS `window.ipc.postMessage` → Rust handler; Rust `evaluate_script` ile push.

use crate::shared::uilog;
use riflo_crypto::TrustedPeers;
use riflo_net::{DiscoveredPeer, PeerId};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

/// JS tarafına push edilen cihaz kaydı.
#[derive(Clone, serde::Serialize)]
struct DeviceJson {
    peer_id: String,
    name: String,
    platform: String,
    online: bool,
    trusted: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    mac: Option<String>,
}

#[derive(Default)]
struct UiState {
    devices: HashMap<String, DeviceJson>,
    session_state: Option<serde_json::Value>,
    chat_pending: Vec<(bool, String)>,
    last_cursor_push: u32,
    last_monitor_push: usize,
    last_shape_generation: u64,
    monitor_count: u8,
    files_state: Option<serde_json::Value>,
    pair_code: Option<String>,
    notice: Option<String>,
    dirty: bool,
}

/// IPC'den gelen komutlar — event loop'ta işlenir.
#[derive(Debug)]
enum Cmd {
    Connect { peer: String },
    Wake { peer: String },
    Pair { peer: String, pin: String },
    PairStart,
    PairEnd,
    Disconnect,
    RequestKeyframe,
    AudioMute { muted: bool },
    MicToggle,
    Forget { peer: String },
    Setting { key: String, value: serde_json::Value },
    SessionAction(String),
    ChatSend(String),
    ChatHostSend(String),
    HostChatRead,
    QualitySet(String),
    MonitorSet(u8),
    FilesList(String),
    FilesPull(String),
    FileSend,
    FileDrop(Vec<std::path::PathBuf>),
    WindowDrag,
    WindowMinimize,
    WindowMaximize,
    WindowClose,
    OpenConnectSheet,
    Input(riflo_protocol::InputMessage),
    JsLog { level: String, text: String },
}

fn parse_cmd(body: &str) -> Option<Cmd> {
    let v: serde_json::Value = serde_json::from_str(body).ok()?;
    let cmd = v.get("cmd")?.as_str()?;
    match cmd {
        "connect" => Some(Cmd::Connect { peer: v.get("peer")?.as_str()?.to_string() }),
        "wake" => Some(Cmd::Wake { peer: v.get("peer")?.as_str()?.to_string() }),
        "pair" => Some(Cmd::Pair {
            peer: v.get("peer")?.as_str()?.to_string(),
            pin: v.get("pin")?.as_str()?.to_string(),
        }),
        "pair_start" => Some(Cmd::PairStart),
        "pair_end" => Some(Cmd::PairEnd),
        "disconnect" => Some(Cmd::Disconnect),
        "keyframe" => Some(Cmd::RequestKeyframe),
        "mic_toggle" => Some(Cmd::MicToggle),
        "audio_mute" => Some(Cmd::AudioMute {
            muted: v.get("muted")?.as_bool()?,
        }),
        "forget" => Some(Cmd::Forget { peer: v.get("peer")?.as_str()?.to_string() }),
        "setting" => Some(Cmd::Setting {
            key: v.get("key")?.as_str()?.to_string(),
            value: v.get("value").cloned().unwrap_or(serde_json::Value::Null),
        }),
        "open_connect_sheet" => Some(Cmd::OpenConnectSheet),
        "input" => parse_input(&v).map(Cmd::Input),
        "jslog" => Some(Cmd::JsLog {
            level: v.get("level").and_then(|x| x.as_str()).unwrap_or("info").to_string(),
            text: v.get("text").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        }),
        "chat_send" => Some(Cmd::ChatSend(v.get("text")?.as_str()?.to_string())),
        "chat_host_send" => Some(Cmd::ChatHostSend(v.get("text")?.as_str()?.to_string())),
        "host_chat_read" => Some(Cmd::HostChatRead),
        "files_list" => Some(Cmd::FilesList(v.get("path")?.as_str()?.to_string())),
        "files_pull" => Some(Cmd::FilesPull(v.get("path")?.as_str()?.to_string())),
        "file_send" => Some(Cmd::FileSend),
        "file_drop" => Some(Cmd::FileDrop(
            v.get("paths")?
                .as_array()?
                .iter()
                .filter_map(|x| x.as_str())
                .map(std::path::PathBuf::from)
                .collect(),
        )),
        "window_drag" => Some(Cmd::WindowDrag),
        "window_minimize" => Some(Cmd::WindowMinimize),
        "window_maximize" => Some(Cmd::WindowMaximize),
        "window_close" => Some(Cmd::WindowClose),
        "quality_set" => Some(Cmd::QualitySet(v.get("profile")?.as_str()?.to_string())),
        "monitor_set" => Some(Cmd::MonitorSet(v.get("index")?.as_u64()? as u8)),
        other if other.starts_with("session_") => Some(Cmd::SessionAction(other.to_string())),
        _ => None,
    }
}

fn parse_input(v: &serde_json::Value) -> Option<riflo_protocol::InputMessage> {
    use riflo_protocol::{InputMessage, KeyAction, MouseButton};
    let kind = v.get("kind")?.as_str()?;
    let num = |k: &str| v.get(k).and_then(|x| x.as_i64());
    Some(match kind {
        "key" => InputMessage::Key {
            usage_id: num("usage")? as u32,
            action: if num("down")? == 1 { KeyAction::Down } else { KeyAction::Up },
        },
        "move" => InputMessage::MouseMove {
            mode: riflo_protocol::MouseMoveMode::Absolute,
            x: num("x")? as i32,
            y: num("y")? as i32,
        },
        "button" => InputMessage::MouseButton {
            button: match num("button")? {
                1 => MouseButton::Right,
                2 => MouseButton::Middle,
                _ => MouseButton::Left,
            },
            action: if num("down")? == 1 { KeyAction::Down } else { KeyAction::Up },
        },
        "scroll" => InputMessage::Scroll {
            dx: num("dx")? as i16,
            dy: num("dy")? as i16,
        },
        _ => return None,
    })
}

/// Son wire-frame deposu — custom protocol handler buradan okur.
/// annexb bitstream + codec + keyframe flag; seq her karede artar.
#[derive(Default, Clone)]
struct WireSlot {
    seq: u64,
    codec: u8,
    keyframe: bool,
    pts_ns: u64, written_ms: u64, data: Vec<u8>,
}

/// son N karelik halka tampon — tek slot polling'de kare kaybina yol aciyordu;
/// delta zinciri kopunca decoder keyframe'e kadar kilitleniyordu
#[derive(Default)]
struct WireRing {
    frames: std::collections::VecDeque<WireSlot>,
    next_seq: u64,
}
// 48 kare @56fps = 857ms tampon — fetch throughput uretime yetisemediginde
// ring dolu kalip decode 857ms geriden geliyordu (roundtrip latency 850ms olculdu).
// gercek zamanli yayinda backlog birikmektense gap+keyframe recovery daha ucuz:
// cap 8 = worst-case 143ms, keyframe istegi 100ms icinde taze akis getirir
const WIRE_RING_CAP: usize = 16;

// real-time media uygulaması standardı (Discord/Teams kalıbı): pencere occluded/locked
// olduğunda Chromium timer'ları 1Hz'e düşürür — video fetch loop'u 1fps'e iner ve
// stall watchdog sahte reconnect loop'u üretir. kilitli konsolda ses akışı da kesilir.
const BG_TIMER_ARGS: &str = "--disable-background-timer-throttling --disable-renderer-backgrounding --disable-backgrounding-occluded-windows";

static WIRE_STORE: std::sync::OnceLock<Arc<Mutex<WireRing>>> = std::sync::OnceLock::new();

static HVCC_STORE: Mutex<Option<Vec<u8>>> = Mutex::new(None);

pub fn run() -> ! {
    use tao::event_loop::{ControlFlow, EventLoopBuilder};
    use tao::window::WindowBuilder;
    use wry::WebViewBuilder;
    #[cfg(target_os = "windows")]
    use wry::WebViewBuilderExtWindows;

    std::panic::set_hook(Box::new(|info| {
        uilog(&format!("PANIC webui: {info}"));
    }));
    uilog("webui: run() girildi");
    crate::l10n::load();

    // wire video deposu + tap — client frame_cb'si wire bitstream'i buraya yazar;
    // custom protocol handler JS fetch'ine annexb kareyi binary olarak verir
    let wire_store = Arc::new(Mutex::new(WireRing::default()));
    let _ = WIRE_STORE.set(Arc::clone(&wire_store));
    {
        let wire_store = Arc::clone(&wire_store);
        let _ = crate::client::WIRE_TAP.set(Arc::new(move |codec: u8, keyframe: bool, pts_ns: u64, bytes: &[u8]| {
            // wire'in length-prefixed hali saklanir — webcodecs spec: description'li
            // (hvcc) hevc decode'da chunk data length-prefixed OLMALI (iso14496-15
            // canonical); annexb yalnizca descriptionsuz fallback'te kullanilir.
            // annexb conversion'i js tarafinda fallback olarak yapiliyor.
            let wire_lp = bytes.to_vec();
            if wire_lp.is_empty() {
                return;
            }
            // hevc keyframe'lerde hvcc description'i rust tarafinda kur — windows mf
            // hardware decode yalnizca description'li config ile calisiyor. js tarafindaki
            // build denemesi emulation-prevention/parse tuzaklariyla hata uretiyordu
            // (decoder fatal 'Decoder error'); rust builder birim testli.
            if keyframe && codec != 3 {
                if let Some(hvcc) = riflo_host_win::wire::build_hvcc_from_length_prefixed(bytes) {
                    if let Ok(mut slot) = HVCC_STORE.lock() {
                        *slot = Some(hvcc);
                    }
                }
            }
            if let Ok(mut ring) = wire_store.lock() {
                ring.next_seq += 1;
                let seq = ring.next_seq;
                let len = wire_lp.len();
                let written_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
                ring.frames.push_back(WireSlot { seq, codec, keyframe, pts_ns, written_ms, data: wire_lp });
                while ring.frames.len() > WIRE_RING_CAP {
                    ring.frames.pop_front();
                }
                if seq == 1 {
                    uilog(&format!("wiretap: ilk kare codec={} len={}", codec, len));
                }
            }
        }));
    }

    // host daemon arka planda — egui akışıyla aynı
    std::thread::spawn(crate::host::run);

    // tokio runtime — discovery/session task'ları için
    let runtime = tokio::runtime::Runtime::new().expect("webui runtime");
    let rt_handle = runtime.handle().clone();
    std::thread::spawn(move || {
        runtime.block_on(std::future::pending::<()>());
    });

    let state = Arc::new(Mutex::new(UiState::default()));
    let (cmd_tx, cmd_rx) = std::sync::mpsc::channel::<Cmd>();
    // egui UiEvent kanalı — connect_shared buna yazar
    let (uievent_tx, uievent_rx) = std::sync::mpsc::channel::<crate::shared::UiEvent>();

    // trusted kayıtları state'e önceden yükle
    {
        let state = Arc::clone(&state);
        rt_handle.spawn(async move {
            let trusted = TrustedPeers::persistent("riflo-default-trusted");
            trusted.load().ok();
            if let Ok(records) = trusted.records() {
                let mut guard = state.lock().unwrap();
                for record in records {
                    let Ok(peer_id) = riflo_net::PeerId::from_bytes(record.public_key.as_bytes()) else {
                        continue;
                    };
                    guard.devices.insert(peer_id.to_string(), DeviceJson {
                        peer_id: peer_id.to_string(),
                        name: record.metadata.name.clone(),
                        platform: String::new(),
                        online: false,
                        trusted: true,
                        mac: None,
                    });
                    guard.dirty = true;
                }
            }
        });
    }

    // mDNS discovery — bulunan peer'lari state'e yaz
    {
        let state = Arc::clone(&state);
        rt_handle.spawn(async move {
            let Ok(browser) = riflo_net::MdnsBrowser::start() else {
                uilog("webui: mdns browser baslatilamadi");
                return;
            };
            loop {
                match browser.next_event().await {
                    Ok(riflo_net::BrowseEvent::Found(peer)) => {
                        apply_peer_found(&state, &peer);
                    }
                    Ok(riflo_net::BrowseEvent::Lost(name)) => {
                        let mut guard = state.lock().unwrap();
                        if let Some(d) = guard.devices.get_mut(&name) {
                            // trusted kayıtlar kalır — sadece offline'a düş
                            d.online = false;
                            guard.dirty = true;
                        }
                    }
                    Err(_) => break,
                }
            }
        });
    }

    let event_loop = EventLoopBuilder::new().build();
    let window = WindowBuilder::new()
        .with_title("Riflo")
        .with_decorations(false)
        .with_inner_size(tao::dpi::LogicalSize::new(1140.0, 780.0))
        .with_min_inner_size(tao::dpi::LogicalSize::new(900.0, 600.0))
        .build(&event_loop)
        .expect("pencere");

    let html = std::env::var("RIFLO_WEBUI_HTML")
        .ok()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_else(|| include_str!("../assets/webui/index.html").to_string());
    uilog(&format!("webui: html {} bytes", html.len()));

    let cmd_tx_ipc = cmd_tx.clone();
    let cmd_tx_drop = cmd_tx.clone();
    let wire_store_proto = Arc::clone(&wire_store);
    let html_bytes = html.clone().into_bytes();
    let builder = WebViewBuilder::new();
    // https scheme zorunlu — http://riflo.localhost secure context sayilmadigi icin
    // WebCodecs (VideoDecoder) tanimlanmiyordu; https ile secure context aciliyor
    #[cfg(target_os = "windows")]
    let builder = {
        use wry::WebViewBuilderExtWindows;
        let builder = builder.with_https_scheme(true);
        // test altyapisi: RIFLO_CDP=1 ile CDP remote debugging acilir (production'da kapali)
        // default args'lari koruyup uzerine debugging portu ekleniyor (wry dokumani:
        // with_additional_browser_args default'lari override eder)
        if std::env::var("RIFLO_CDP").is_ok() {
            uilog("webui: CDP remote debugging acik (9222)");
            builder.with_additional_browser_args(
                format!("--disable-features=msWebOOUI,msPdfOOUI,msSmartScreenProtection --autoplay-policy=no-user-gesture-required --remote-debugging-port=9222 {}", BG_TIMER_ARGS),
            )
        } else {
            builder.with_additional_browser_args(BG_TIMER_ARGS.to_string())
        }
    };
    let builder = builder
        .with_custom_protocol("riflo".to_string(), move |_id, req| {
            // /video — son wire kareyi binary dondurur: [1B codec][1B keyframe][8B seq le][annexb]
            // ?since=N ile istenirse ve seq ayniysa 204 bos doner (js stale frame'i atlar)
            let path = req.uri().path();
            // index — html string ile yuklemek secure context VERMEZ (VideoDecoder undefined);
            // sayfa protocol uzerinden servis edilip with_url ile yuklenmeli
            if path == "/" || path == "/index.html" {
                return wry::http::Response::builder()
                    .status(200)
                    .header("content-type", "text/html; charset=utf-8")
                    .body(std::borrow::Cow::Owned(html_bytes.clone()))
                    .unwrap();
            }
            if path == "/hvcc" {
                let data = HVCC_STORE.lock().ok().and_then(|g| g.clone()).unwrap_or_default();
                if data.is_empty() {
                    return wry::http::Response::builder()
                        .status(204)
                        .body(std::borrow::Cow::Owned(Vec::new()))
                        .unwrap();
                }
                return wry::http::Response::builder()
                    .status(200)
                    .header("content-type", "application/octet-stream")
                    .body(std::borrow::Cow::Owned(data))
                    .unwrap();
            }
            if path == "/video" {
                let since: u64 = req
                    .uri()
                    .query()
                    .and_then(|q| q.strip_prefix("since="))
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0);
                let payload = {
                    let ring = wire_store_proto.lock().unwrap();
                    let mut buf = Vec::new();
                    // since'tan sonraki tum kareler — ust uste: [codec][key][seq][len][data]
                    let mut n = 0u32;
                    let mut oldest_residence_ms = 0u128;
                    for f in ring.frames.iter().filter(|f| f.seq > since) {
                        buf.push(f.codec);
                        buf.push(u8::from(f.keyframe));
                        buf.extend_from_slice(&f.seq.to_le_bytes());
                        buf.extend_from_slice(&f.pts_ns.to_le_bytes());
                        buf.extend_from_slice(&(f.data.len() as u32).to_le_bytes());
                        buf.extend_from_slice(&f.data);
                        n += 1;
                        let now_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
                        oldest_residence_ms = oldest_residence_ms.max(now_ms.saturating_sub(f.written_ms) as u128);
                    }
                    // ring residence: kare ring'de ne kadar bekliyor — fetch buffering
                    // bileseni. input roundtrip decomposition'in client-side suphelisi
                    if n > 0 {
                        static LAST_LOG: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
                        let now_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
                        let prev = LAST_LOG.load(std::sync::atomic::Ordering::Relaxed);
                        if now_ms.saturating_sub(prev) > 4000 {
                            LAST_LOG.store(now_ms, std::sync::atomic::Ordering::Relaxed);
                            uilog(&format!("ring-residence: batch={} kare oldest={}ms ringlen={}", n, oldest_residence_ms, ring.frames.len()));
                        }
                    }
                    buf
                };
                if payload.is_empty() {
                    return wry::http::Response::builder()
                        .status(204)
                        .body(std::borrow::Cow::Owned(Vec::new()))
                        .unwrap();
                }
                return wry::http::Response::builder()
                    .status(200)
                    .header("content-type", "application/octet-stream")
                    .header("access-control-allow-origin", "*")
                    .body(std::borrow::Cow::Owned(payload))
                    .unwrap();
            }
            wry::http::Response::builder()
                .status(404)
                .body(std::borrow::Cow::Owned(Vec::new()))
                .unwrap()
        })
        .with_url("https://riflo.localhost/index.html")
        .with_drag_drop_handler(move |event| {
            if let wry::DragDropEvent::Drop { paths, .. } = event {
                if !paths.is_empty() {
                    let _ = cmd_tx_drop.send(Cmd::FileDrop(paths));
                }
                true
            } else {
                // enter/over/leave — webview navigate etmesin diye tumunu tiket
                true
            }
        })
        .with_ipc_handler(move |req| {
            let body = req.body();
            if let Some(cmd) = parse_cmd(body) {
                let _ = cmd_tx_ipc.send(cmd);
            }
        })
        .with_transparent(false);

    // pencereyi once gorunur yap — webview2 hic gosterilmemis hwnd'de 0x80070578
    window.set_visible(true);

    let mut webview = None;
    let mut builder = Some(builder);
    // aktif session input kanallari — session komutlarini iletmek icin
    let mut active_input_tx: Option<tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>> = None;
    let mut active_session: Option<std::sync::Arc<riflo_net::ClientSession>> = None;
    let mut mic_stop: Option<std::sync::Arc<std::sync::atomic::AtomicBool>> = None;
    let mut active_peer: Option<String> = None;

    event_loop.run(move |event, _, control_flow| {
        *control_flow = ControlFlow::WaitUntil(std::time::Instant::now() + std::time::Duration::from_millis(200));
        match event {
            tao::event::Event::WindowEvent {
                event: tao::event::WindowEvent::CloseRequested,
                ..
            } => *control_flow = ControlFlow::Exit,
            tao::event::Event::RedrawRequested(_) | tao::event::Event::Resumed => {
                if webview.is_none() && builder.is_some() {
                    match builder.take().unwrap().build(&window) {
                        Ok(wv) => {
                            uilog("webui: webview kuruldu");
                            webview = Some(wv);
                        }
                        Err(e) => uilog(&format!("webui: webview hata {e:?}")),
                    }
                }
            }
            _ => {}
        }

        // tray "goster" istegi — egui doneminden kalan zincir webui'ye tasindi
        if crate::shared::SHOW_WINDOW.swap(false, std::sync::atomic::Ordering::Relaxed) {
            window.set_minimized(false);
            window.set_focus();
        }

        // IPC komutlarini isle
        while let Ok(cmd) = cmd_rx.try_recv() {
            match cmd {
                Cmd::Connect { peer } => {
                    if let Ok(p) = peer.parse::<PeerId>() {
                        uilog(&format!("webui: connect {peer}"));
                        // onceki oturumun kapandi/failed push'u beklemede olabilir — dusur,
                        // yoksa yeni oturum acilir acilmaz js tarafi kapatir (yaris)
                        {
                            let mut guard = state.lock().unwrap();
                            let stale = guard
                                .session_state
                                .as_ref()
                                .and_then(|ss| ss.get("state"))
                                .and_then(|s| s.as_str())
                                .map(|s| s == "closed" || s == "failed")
                                .unwrap_or(false);
                            if stale {
                                guard.session_state = None;
                            }
                        }
                        crate::client::connect_shared(p, uievent_tx.clone());
                    }
                }
                Cmd::Wake { peer } => {
                    let mac_str = {
                        let guard = state.lock().unwrap();
                        guard.devices.get(&peer).and_then(|d| d.mac.clone())
                    };
                    match mac_str {
                        Some(mac_str) => {
                            uilog(&format!("webui: wake {peer} mac={mac_str}"));
                            let octets: Vec<u8> = mac_str
                                .split(':')
                                .filter_map(|x| u8::from_str_radix(x, 16).ok())
                                .collect();
                            if octets.len() == 6 {
                                let rt = rt_handle.clone();
                                std::thread::spawn(move || {
                                    rt.spawn(async move {
                                        let broadcast = std::net::SocketAddr::new(
                                            std::net::IpAddr::V4(std::net::Ipv4Addr::BROADCAST),
                                            riflo_net::WOL_DEFAULT_PORT,
                                        );
                                        let result = riflo_net::send_wake_on_lan(&octets, broadcast).await;
                                        uilog(&format!("webui: wol sonuc {:?}", result.is_ok()));
                                    });
                                });
                                let mut guard = state.lock().unwrap();
                                guard.notice = Some("Uyandırma paketi gönderildi".to_string());
                                guard.dirty = true;
                            }
                        }
                        None => {
                            let mut guard = state.lock().unwrap();
                            guard.notice = Some("MAC adresi bilinmiyor — cihaz LAN'da hiç görülmedi".to_string());
                            guard.dirty = true;
                        }
                    }
                }
                Cmd::Pair { peer, pin } => {
                    uilog(&format!("webui: pair {peer}"));
                    let tx = uievent_tx.clone();
                    std::thread::spawn(move || {
                        let result = crate::client::pair_and_save(Some(&peer), &pin);
                        let _ = tx.send(crate::shared::UiEvent::PairResult(result));
                    });
                }
                Cmd::PairStart => {
                    uilog("webui: pair_start");
                    let pin = crate::host::request_pairing_arm();
                    let mut guard = state.lock().unwrap();
                    guard.pair_code = pin;
                    guard.dirty = true;
                }
                Cmd::PairEnd => {
                    crate::host::cancel_pairing_arm();
                    let mut guard = state.lock().unwrap();
                    guard.pair_code = None;
                    guard.dirty = true;
                }
                Cmd::Disconnect => {
                    uilog("webui: disconnect");
                    if let Some(stop) = mic_stop.take() {
                        stop.store(true, std::sync::atomic::Ordering::Relaxed);
                    }
                    crate::client::AUDIO_MUTED.store(false, std::sync::atomic::Ordering::Relaxed);
                    active_input_tx = None;
                    active_peer = None;
                    // session'i gercekten kapat — None birakmak zombi birakiyordu:
                    // task'ler/connection yasamaya devam edip host'a zombi session
                    // birakiyor, churn sonrasi video decode bir daha kurulamiyordu
                    if let Some(session) = active_session.take() {
                        session.shutdown();
                    }
                    let mut guard = state.lock().unwrap();
                    guard.session_state = Some(serde_json::json!({"state": "closed"}));
                    guard.dirty = true;
                }
                Cmd::RequestKeyframe => {
                    if let Some(session) = &active_session {
                        let session = Arc::clone(session);
                        rt_handle.spawn(async move {
                            let _ = session.request_keyframe().await;
                        });
                        uilog("webui: keyframe istendi");
                    }
                }
                Cmd::AudioMute { muted } => {
                    crate::client::AUDIO_MUTED.store(muted, std::sync::atomic::Ordering::Relaxed);
                    uilog(&format!("webui: audio mute={muted}"));
                }
                Cmd::MicToggle => {
                    if mic_stop.take().is_some() {
                        // acik — durdur (thread join handle'i drop edilir, flag ile cikar)
                        uilog("webui: mic kapatildi");
                    } else if let Some(session) = &active_session {
                        let session = std::sync::Arc::clone(session);
                        let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
                        let stop_thread = std::sync::Arc::clone(&stop);
                        std::thread::spawn(move || {
                            // com nesneleri send degil — capture bu thread'de dogar ve burada yasar
                            let cap = match riflo_host_win::WasapiMicCapture::new() {
                                Ok(c) => c,
                                Err(err) => {
                                    uilog(&format!("mic: capture acilamadi — {err}"));
                                    return;
                                }
                            };
                            let (rate, ch) = cap.format();
                            uilog(&format!("mic: capture aktif {rate}hz {ch}ch"));
                            while !stop_thread.load(std::sync::atomic::Ordering::Relaxed) {
                                std::thread::sleep(std::time::Duration::from_millis(15));
                                if let Ok(pcm) = cap.read_pending() {
                                    if !pcm.is_empty() {
                                        let _ = session.send_audio_pcm(&pcm);
                                    }
                                }
                            }
                            uilog("mic: capture durdu");
                        });
                        mic_stop = Some(stop);
                        uilog("webui: mic acildi");
                    } else {
                        uilog("webui: mic — aktif oturum yok");
                    }
                }
                Cmd::Forget { peer } => {
                    uilog(&format!("webui: forget {peer}"));
                    let trusted = TrustedPeers::persistent("riflo-default-trusted");
                    trusted.load().ok();
                    if let Ok(pk) = peer.parse::<PeerId>() {
                        if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(pk.as_bytes()) {
                            let _ = trusted.revoke(&key);
                        }
                    }
                    state.lock().unwrap().devices.remove(&peer);
                    state.lock().unwrap().dirty = true;
                }
                Cmd::Setting { key, value } => {
                    uilog(&format!("webui: setting {key}={value}"));
                    if key == "language" {
                        if let Some(lang) = value.as_str() {
                            crate::l10n::save_preference(lang);
                        }
                    }
                    if key == "clipboard_sync" || key == "lan_only" {
                        if let Some(on) = value.as_bool() {
                            crate::settings::set_bool(&key, on);
                            uilog(&format!("webui: ayar {key}={on} kaydedildi"));
                        }
                    }
                    if key == "remote_access" {
                        if let Some(host) = crate::host::HOST_STATE.get() {
                            let on = value.as_bool().unwrap_or(true);
                            host.remote_access.store(on, std::sync::atomic::Ordering::Relaxed);
                            uilog(&format!("webui: uzaktan erisim {on}"));
                        }
                    }
                    if key == "privacy_shield" {
                        if let Some(on) = value.as_bool() {
                            crate::settings::set_bool("privacy_shield", on);
                            if let Some(host) = crate::host::HOST_STATE.get() {
                                host.privacy_shield.store(on, std::sync::atomic::Ordering::Relaxed);
                                // tray dongusu count degisiminde uygular; aninda etki icin
                                crate::shared::PRIVACY_TOGGLED.store(true, std::sync::atomic::Ordering::Relaxed);
                            }
                            uilog(&format!("webui: gizlilik modu {on}"));
                        }
                    }
                }
                Cmd::FilesList(path) => {
                    if let Some(session) = &active_session {
                        let conn = session.connection().clone();
                        let tx = uievent_tx.clone();
                        let peer = active_peer.clone().unwrap_or_default();
                        rt_handle.spawn(async move {
                            match riflo_net::request_directory(&conn, &path).await {
                                Ok((path, entries)) => {
                                    let _ = tx.send(crate::shared::UiEvent::DirListing { peer, path, entries });
                                }
                                Err(err) => {
                                    let _ = tx.send(crate::shared::UiEvent::DirError { peer, error: err.to_string() });
                                }
                            }
                        });
                    }
                }
                Cmd::FilesPull(remote) => {
                    uilog(&format!("webui: pull {remote}"));
                    if let Some(session) = &active_session {
                        let conn = session.connection().clone();
                        rt_handle.spawn(async move {
                            match riflo_net::request_pull(&conn, &remote).await {
                                Ok(()) => uilog("webui: pull istek ok — offer bekleniyor"),
                                Err(e) => uilog(&format!("webui: pull hata {e}")),
                            }
                        });
                    }
                }
                Cmd::FileSend => {
                    uilog("webui: file_send cmd alindi");
                    if active_session.is_some() {
                        // modal dialog event loop'u bloklamasin — ayri thread,
                        // secim FileDrop olarak geri doner
                        let tx = cmd_tx.clone();
                        std::thread::spawn(move || {
                            let picked = pick_file_dialog();
                            uilog(&format!("webui: file_send secim={:?}", picked));
                            if let Some(path) = picked {
                                let _ = tx.send(Cmd::FileDrop(vec![path]));
                            }
                        });
                    } else {
                        uilog("webui: file_send — oturum yok");
                    }
                }
                Cmd::FileDrop(paths) => {
                    if let Some(session) = &active_session {
                        let conn = session.connection().clone();
                        uilog(&format!("webui: drop {} dosya", paths.len()));
                        send_files(conn, paths, &rt_handle, &state);
                    } else {
                        uilog("webui: drop — oturum yok");
                    }
                }
                Cmd::WindowDrag => {
                    let _ = window.drag_window();
                }
                Cmd::WindowMinimize => window.set_minimized(true),
                Cmd::WindowMaximize => window.set_maximized(!window.is_maximized()),
                Cmd::WindowClose => *control_flow = ControlFlow::Exit,
                Cmd::SessionAction(action) => {
                    uilog(&format!("webui: {action}"));
                }
                Cmd::ChatSend(text) => {
                    if let Some(session) = &active_session {
                        let session = Arc::clone(session);
                        let text2 = text.clone();
                        rt_handle.spawn(async move {
                            let _ = session.send_chat(text2).await;
                        });
                        let mut guard = state.lock().unwrap();
                        guard.chat_pending.push((true, text));
                        guard.dirty = true;
                    }
                }
                Cmd::ChatHostSend(text) => {
                    // son mesaj gelen host session'a cevap — macOS host paneli parity
                    let target = crate::shared::HOST_CHAT.lock().ok()
                        .and_then(|hc| hc.session.as_ref().and_then(|w| w.upgrade()));
                    if let Some(session) = target {
                        let text2 = text.clone();
                        rt_handle.spawn(async move {
                            let _ = session.send_chat(text2).await;
                        });
                        if let Ok(mut hc) = crate::shared::HOST_CHAT.lock() {
                            hc.messages.push((true, text));
                        }
                        state.lock().unwrap().dirty = true;
                    }
                }
                Cmd::HostChatRead => {
                    if let Ok(mut hc) = crate::shared::HOST_CHAT.lock() {
                        hc.unread = 0;
                    }
                }
                Cmd::QualitySet(profile) => {
                    uilog(&format!("webui: quality_set {profile}"));
                    if let Some(session) = &active_session {
                        let session = Arc::clone(session);
                        let q = match profile.as_str() {
                            "fluent" => riflo_protocol::Quality::Fluent,
                            "sharp" => riflo_protocol::Quality::Sharp,
                            _ => riflo_protocol::Quality::Balanced,
                        };
                        rt_handle.spawn(async move {
                            let _ = session.send_quality_profile(q).await;
                        });
                    }
                }
                Cmd::MonitorSet(index) => {
                    uilog(&format!("webui: monitor_set {index}"));
                    if let Some(session) = &active_session {
                        let session = Arc::clone(session);
                        rt_handle.spawn(async move {
                            let _ = session.select_monitor(index).await;
                        });
                    }
                }
                Cmd::Input(msg) => {
                    if let Some(tx) = &active_input_tx {
                        let _ = tx.send(msg);
                    }
                }
                Cmd::JsLog { level, text } => {
                    uilog(&format!("js[{level}]: {text}"));
                }
                Cmd::OpenConnectSheet => {}
            }
        }

        // egui UiEvent'lerini isle (connect_shared sonuclari)
        while let Ok(ev) = uievent_rx.try_recv() {
            match ev {
                crate::shared::UiEvent::SessionStarted { peer, session, frame_slot: _, input_tx } => {
                    uilog(&format!("webui: session started {peer}"));
                    let count = crate::client::monitor_count_for(&session);
                    let tx = uievent_tx.clone();
                    let peer_cb = peer.clone();
                    session.set_chat_callback(Box::new(move |text| {
                        let _ = tx.send(crate::shared::UiEvent::ChatMessage { peer: peer_cb.clone(), text });
                    }));
                    active_input_tx = Some(input_tx);
                    active_peer = Some(peer);
                    // kalici dosya alicisi — pull yaniti offer stream'i olarak gec gelir,
                    // gecici loop yarasi kaybetmesin diye oturum boyunca yasar
                    let conn = session.connection().clone();
                    rt_handle.spawn(async move {
                        let offer: riflo_net::OfferCallback = std::sync::Arc::new(move |incoming| {
                            tokio::spawn(async move {
                                let downloads = std::env::var("USERPROFILE").unwrap_or_else(|_| "C:\\".into()) + "\\Downloads";
                                let target = std::path::PathBuf::from(downloads).join(&incoming.name);
                                uilog(&format!("webui: dosya geliyor {} -> {}", incoming.name, target.display()));
                                let ok = incoming.accept(target).await;
                                uilog(&format!("webui: dosya alma sonuc={ok}"));
                            });
                        });
                        let progress: riflo_net::RecvProgressCallback = std::sync::Arc::new(|_, _, _, _| {});
                        riflo_net::file_accept_loop(conn, offer, progress).await;
                    });
                    active_session = Some(session);
                    let mut guard = state.lock().unwrap();
                    // monitor listesi host'tan sonra gelebilir — en az 1 varsay
                    let count = count.max(1);
                    guard.monitor_count = count;
                    guard.session_state = Some(serde_json::json!({"state": "connected", "monitors": count}));
                    guard.dirty = true;
                }
                crate::shared::UiEvent::ChatMessage { peer: _, text } => {
                    uilog(&format!("webui: chat geldi: {}", &text[..text.len().min(40)]));
                    let mut guard = state.lock().unwrap();
                    guard.chat_pending.push((false, text));
                    guard.dirty = true;
                }
                crate::shared::UiEvent::SessionFailed { peer, error } => {
                    uilog(&format!("webui: session failed {peer}: {error}"));
                    // untrusted rejection typed işaretlenir — js tarafı reconnect
                    // loop'una GİRMEZ, re-pair sheet açar (self-heal zinciri)
                    let untrusted = error.starts_with("UNTRUSTED:");
                    let mut guard = state.lock().unwrap();
                    guard.session_state = Some(serde_json::json!({
                        "state": "failed",
                        "message": error,
                        "untrusted": untrusted,
                        "peer": peer,
                    }));
                    guard.dirty = true;
                }
                crate::shared::UiEvent::PairResult(Ok(())) => {
                    uilog("webui: pair ok");
                    state.lock().unwrap().session_state = Some(serde_json::json!({"state": "paired"}));
                    state.lock().unwrap().dirty = true;
                    // trusted listesi degisti — yeniden yukle
                    let state2 = Arc::clone(&state);
                    rt_handle.spawn(async move {
                        let trusted = TrustedPeers::persistent("riflo-default-trusted");
                        trusted.load().ok();
                        if let Ok(records) = trusted.records() {
                            let mut guard = state2.lock().unwrap();
                            for record in records {
                                let Ok(peer_id) = riflo_net::PeerId::from_bytes(record.public_key.as_bytes()) else { continue };
                                guard.devices.entry(peer_id.to_string()).or_insert_with(|| DeviceJson {
                                    peer_id: peer_id.to_string(),
                                    name: record.metadata.name.clone(),
                                    platform: String::new(),
                                    online: false,
                                    trusted: true,
                                    mac: None,
                                }).trusted = true;
                                guard.dirty = true;
                            }
                        }
                    });
                }
                crate::shared::UiEvent::PairResult(Err(e)) => {
                    uilog(&format!("webui: pair hata {e}"));
                }
                crate::shared::UiEvent::DirListing { path, entries, .. } => {
                    let mut guard = state.lock().unwrap();
                    let items: Vec<serde_json::Value> = entries.iter().map(|e| serde_json::json!({
                        "name": e.name, "dir": e.is_dir, "size": e.size,
                    })).collect();
                    guard.files_state = Some(serde_json::json!({"path": path, "entries": items}));
                    guard.dirty = true;
                }
                crate::shared::UiEvent::DirError { error, .. } => {
                    uilog(&format!("webui: dir hata {error}"));
                    let mut guard = state.lock().unwrap();
                    guard.files_state = Some(serde_json::json!({"error": error}));
                    guard.dirty = true;
                }
                crate::shared::UiEvent::PeerFound(peer) => apply_peer_found(&state, &peer),
                crate::shared::UiEvent::PeerLost(name) => {
                    let mut guard = state.lock().unwrap();
                    if let Some(d) = guard.devices.get_mut(&name) {
                        d.online = false;
                        guard.dirty = true;
                    }
                }
                _ => {}
            }
        }

        // state dirty ise JS'e push
        let push = {
            let mut guard = state.lock().unwrap();
            // uzak imlec: atomik slot degistiyse push tetikle — event kanalina
            // tasimadan son konumu tek payload alaninda gonderiyoruz; imlec
            // durunca dirty de set edilmez, sifir maliyet
            let cursor_packed = crate::client::CURSOR_POS.load(std::sync::atomic::Ordering::Relaxed);
            if cursor_packed != guard.last_cursor_push {
                guard.last_cursor_push = cursor_packed;
                guard.dirty = true;
            }
            // cursor shape: bitmap/ref degisiminde generation artar — push tetikle
            let shape_generation = crate::client::CURSOR_SHAPES.lock()
                .map(|c| c.generation)
                .unwrap_or(0);
            if shape_generation != guard.last_shape_generation {
                guard.last_shape_generation = shape_generation;
                guard.dirty = true;
            }
            // monitör listesi host'tan connect sonrasi async gelir — detaylar
            // (cozunurluk/primary) degisimde push edilir, js toolbar dropdown'i doldurur
            let monitor_list_len = crate::client::LAST_MONITORS.lock()
                .map(|m| m.len())
                .unwrap_or(0);
            if monitor_list_len != guard.last_monitor_push {
                guard.last_monitor_push = monitor_list_len;
                guard.dirty = true;
            }
            // host sohbet mesajlari dirty disinda birikir — chat callback'i webui
            // state'ine erisemedigi icin dirty set edemiyor; push loop zorlar
            let host_chat_waiting = crate::shared::HOST_CHAT.lock()
                .map(|hc| !hc.messages.is_empty())
                .unwrap_or(false);
            if host_chat_waiting {
                guard.dirty = true;
            }
            if guard.dirty {
                guard.dirty = false;
                let devices: Vec<&DeviceJson> = guard.devices.values().collect();
                let mut payload = serde_json::json!({ "devices": devices });
                if let Some(fs) = guard.files_state.take() {
                    payload["files"] = fs;
                }
                if !guard.chat_pending.is_empty() {
                    let msgs: Vec<serde_json::Value> = guard.chat_pending.drain(..)
                        .map(|(me, text)| serde_json::json!({"me": me, "text": text}))
                        .collect();
                    payload["chat"] = serde_json::json!(msgs);
                }
                if let Some(notice) = guard.notice.take() {
                    payload["notice"] = serde_json::Value::String(notice);
                }
                // host tarafi sohbet — mesajlar tek seferlik drain, unread badge kalici
                if let Ok(mut hc) = crate::shared::HOST_CHAT.lock() {
                    if !hc.messages.is_empty() {
                        let msgs: Vec<serde_json::Value> = hc.messages.drain(..)
                            .map(|(me, text)| serde_json::json!({"me": me, "text": text}))
                            .collect();
                        payload["host_chat"] = serde_json::json!(msgs);
                    }
                    if hc.unread > 0 {
                        payload["host_chat_unread"] = serde_json::json!(hc.unread);
                    }
                }
                if cursor_packed != 0 {
                    payload["cursor"] = serde_json::json!({
                        "x": (cursor_packed >> 16) & 0xffff,
                        "y": cursor_packed & 0xffff,
                    });
                }
                // aktif cursor shape — rgba base64; js canvas'ta ImageData'ya cevirir
                if let Ok(cache) = crate::client::CURSOR_SHAPES.lock() {
                    if let Some(active) = cache.active {
                        if let Some(shape) = cache.bitmaps.get(&active) {
                            payload["cursor_shape"] = serde_json::json!({
                                "hash": active,
                                "hotspot_x": shape.hotspot_x,
                                "hotspot_y": shape.hotspot_y,
                                "width": shape.width,
                                "height": shape.height,
                                "rgba_b64": crate::client::base64_encode(&shape.rgba),
                            });
                        }
                    }
                }
                if monitor_list_len > 0 {
                    if let Ok(monitors) = crate::client::LAST_MONITORS.lock() {
                        let list: Vec<serde_json::Value> = monitors.iter().map(|m| serde_json::json!({
                            "id": m.monitor_id,
                            "width": m.width,
                            "height": m.height,
                            "primary": m.primary,
                        })).collect();
                        payload["monitors"] = serde_json::json!(list);
                    }
                }
                if let Some(ss) = &guard.session_state {
                    payload["session"] = ss.clone();
                    // session durumu tek seferlik — tekrar gonderme
                    if ss.get("state").and_then(|s| s.as_str()) == Some("closed") {
                        guard.session_state = None;
                    }
                }
                // local peer id — kimlikten
                if let Ok(identity) = crate::identity::load_identity() {
                    if let Ok(peer) = riflo_net::PeerId::from_bytes(identity.public_key().as_bytes()) {
                        payload["peer_id"] = serde_json::Value::String(peer.to_string());
                    }
                }
                payload["lang"] = serde_json::Value::String(crate::l10n::preference());
                payload["settings"] = serde_json::json!({
                    "clipboard_sync": crate::settings::get_bool("clipboard_sync", true),
                    "privacy_shield": crate::host::HOST_STATE.get().map(|h| h.privacy_shield.load(std::sync::atomic::Ordering::Relaxed)).unwrap_or_else(|| crate::settings::get_bool("privacy_shield", false)),
                    "lan_only": crate::settings::get_bool("lan_only", false),
                    "remote_access": crate::host::HOST_STATE.get().map(|h| h.remote_access.load(std::sync::atomic::Ordering::Relaxed)).unwrap_or(true),
                });
                match &guard.pair_code {
                    Some(pin) => payload["pair_code"] = serde_json::Value::String(pin.clone()),
                    None => payload["pair_code"] = serde_json::Value::Null,
                }
                Some(payload)
            } else {
                None
            }
        };
        if let (Some(wv), Some(payload)) = (&webview, push) {
            let json = serde_json::to_string(&payload).unwrap_or_default();
            // json object literal olarak gonderilir (string wrap yok) — elle escape
            // injection yuzeyiydi: uzaktan gelen cihaz adi/chat bu kanala akiyor
            let script = format!("if(window.rifloUpdate) rifloUpdate({json})");
            let _ = wv.evaluate_script(&script);
        }
    });
}

fn apply_peer_found(state: &Arc<Mutex<UiState>>, peer: &DiscoveredPeer) {
    let id = peer.peer_id.to_string();
    // kendi advertise'imizi gosterme — macOS DeviceDirectory `id != localPeerId`
    // parity'si. mdns self-discovery olur; filtrelenmezse kullanici kendi pc'sini
    // "yakinda bulundu" olarak gorur ve kendine eslesme/connect deneyebilir.
    // identity bir kez cache'lenir — her peer event'inde keyring erisiminin
    // blocking/credential-prompt riski discovery task'ini kilitleyebilirdi
    static LOCAL_KEY: std::sync::OnceLock<Option<riflo_crypto::DevicePublicKey>> = std::sync::OnceLock::new();
    let local = LOCAL_KEY.get_or_init(|| {
        crate::identity::load_identity().ok().map(|i| i.public_key())
    });
    if let Some(key) = local {
        if key.as_bytes() == peer.peer_id.as_bytes() {
            return;
        }
    }
    let direct = !peer.direct_addrs.is_empty();
    let mut guard = state.lock().unwrap();
    let entry = guard.devices.entry(id.clone()).or_insert_with(|| DeviceJson {
        peer_id: id.clone(),
        name: String::new(),
        platform: String::new(),
        online: false,
        trusted: false,
        mac: None,
    });
    if let Some(name) = &peer.device_name {
        if !name.is_empty() {
            entry.name = name.clone();
        }
    }
    if let Some(platform) = &peer.platform {
        entry.platform = platform.clone();
    }
    if let Some(mac) = &peer.mac {
        entry.mac = Some(mac.iter().map(|b| format!("{b:02x}")).collect::<Vec<_>>().join(":"));
    }
    // direct addr varsa LAN'da online; trusted kayitlar direct tasimaz
    entry.online = direct || entry.online;
    guard.dirty = true;
}

/// Yerel dosyayi karsi tarafa gonder — rate limit spec'teki kota ile.
fn send_files(
    conn: riflo_net::RifloConnection,
    paths: Vec<std::path::PathBuf>,
    rt: &tokio::runtime::Handle,
    state: &Arc<Mutex<UiState>>,
) {
    for path in paths {
        let conn = conn.clone();
        let state = Arc::clone(state);
        rt.spawn(async move {
            let name = path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("dosya")
                .to_string();
            {
                let mut guard = state.lock().unwrap();
                guard.notice = Some(format!("Gönderiliyor: {name}"));
                guard.dirty = true;
            }
            uilog(&format!("webui: gonderiliyor {name}"));
            let id = (std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.subsec_nanos())
                .unwrap_or(1)) ;
            let result = riflo_net::send_file(&conn, &path, id, 4 * 1024 * 1024, None).await;
            let msg = match &result {
                Ok(outcome) => format!("Gönderildi: {} ({} bayt)", name, outcome.bytes_sent),
                Err(e) => format!("Gönderim hatası: {name}"),
            };
            uilog(&format!("webui: {msg}"));
            if let Err(e) = &result {
                uilog(&format!("webui: detay {e}"));
            }
            let mut guard = state.lock().unwrap();
            guard.notice = Some(msg);
            guard.dirty = true;
        });
    }
}

#[cfg(windows)]
fn pick_file_dialog() -> Option<std::path::PathBuf> {
    use windows::core::PWSTR;
    use windows::Win32::UI::Controls::Dialogs::{GetOpenFileNameW, OPENFILENAMEW, OPEN_FILENAME_FLAGS};
    let mut buf = vec![0u16; 1024];
    let mut title: Vec<u16> = "Dosya gönder".encode_utf16().collect();
    title.push(0);
    let mut ofn = OPENFILENAMEW::default();
    ofn.lStructSize = std::mem::size_of::<OPENFILENAMEW>() as u32;
    ofn.lpstrFile = PWSTR(buf.as_mut_ptr());
    ofn.nMaxFile = buf.len() as u32;
    ofn.lpstrTitle = windows::core::PCWSTR(title.as_ptr());
    ofn.Flags = OPEN_FILENAME_FLAGS(0x00080000 | 0x00001000); // OFN_EXPLORER | FILEMUSTEXIST
    unsafe {
        if GetOpenFileNameW(&mut ofn).as_bool() {
            let end = buf.iter().position(|&c| c == 0).unwrap_or(0);
            let s = String::from_utf16_lossy(&buf[..end]);
            if s.is_empty() {
                None
            } else {
                Some(std::path::PathBuf::from(s))
            }
        } else {
            None
        }
    }
}

#[cfg(not(windows))]
fn pick_file_dialog() -> Option<std::path::PathBuf> {
    None
}

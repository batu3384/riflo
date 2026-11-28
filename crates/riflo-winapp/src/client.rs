//! Kontrol eden taraf (client): uzak cihazın ekranını pencerede gösterir,
//! klavye/fare girdisini iletir, panoyu iki yönlü senkronlar.
//!
//! v1 kapsamı: `riflo.exe connect <peer-id>` — internet üzerinden (iroh relay+
//! holepunch). `riflo.exe pair <peer-id> <pin>` ile önce eşleşme gerekir.
//! Medya zinciri: net frame → MFT decode → mpsc → D3D11 render (UI thread).

#![cfg(windows)]

use std::sync::mpsc as std_mpsc;
use std::sync::{Arc, Mutex};

use riflo_host_win::{ClipboardSync, D3D11Renderer, MftDecoder};
#[allow(unused_imports)]
use riflo_input::windows::{EXTENDED_FLAG, scancode_to_usage};
use riflo_core::ReassemblerConfig;
use riflo_net::{ClientMediaPipeline, ClientSession, DatagramDispatcher, DiscoveredPeer, PeerId};
use riflo_protocol::{ClipboardMessage, InputMessage, KeyAction, MouseButton, MouseMoveMode};
use tokio::sync::mpsc as tokio_mpsc;
use windows::Win32::Foundation::*;
use windows::Win32::UI::Input::KeyboardAndMouse::{ReleaseCapture, SetCapture, VK_F8};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::w;

/// MFT decoder COM işaretçisi Send değil; HEVC/H264 decoder MFT'leri free-threaded
/// (agile) COM nesneleridir ve frame_callback tek session task'inden seri çağrılır.
struct SendDecoder(MftDecoder);
unsafe impl Send for SendDecoder {}

/// WASAPI render da free-threaded kullanılır — audio callback tek session task'inden seri çağrılır.
struct SendRender(riflo_host_win::WasapiRender);
unsafe impl Send for SendRender {}

/// UI thread'e taşınan çözülmüş kare — en yeni kare öncelikli (eski düşer).
struct Decoded {
    nv12: Vec<u8>,
    width: u32,
    height: u32,
}

/// WndProc'un eriştiği paylaşılan durum — CreateWindowExW lparam üzerinden taşınır.
struct WindowState {
    // bkz ClientChannels.endpoint — pencere kapanana dek canlı kalmalı
    _endpoint: riflo_net::RifloEndpoint,
    input_tx: tokio_mpsc::UnboundedSender<InputMessage>,
    monitor_tx: tokio_mpsc::UnboundedSender<u8>,
    monitor_count: Arc<std::sync::atomic::AtomicU32>,
    monitor_current: std::sync::atomic::AtomicU32,
    clip_tx: tokio_mpsc::UnboundedSender<ClipboardMessage>,
    frame_rx: std_mpsc::Receiver<Decoded>,
    remote_clip_rx: std_mpsc::Receiver<ClipboardMessage>,
    video_size: Mutex<(u32, u32)>,
    renderer: Mutex<Option<D3D11Renderer>>,
    clipboard: Mutex<ClipboardSync>,
}

pub fn connect_and_run(peer_text: Option<&str>) -> Result<(), String> {
    let peer = match peer_text {
        Some(text) => Some(text.parse::<PeerId>().map_err(|_| format!("geçersiz peer id: {text}"))?),
        None => None,
    };
    let runtime = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    let channels = runtime.block_on(setup(peer))?;
    // runtime drop olmasın: net task'leri pencere ömrünce yaşamalı
    std::mem::forget(runtime);
    run_window(channels);
    Ok(())
}

/// Eşleşme: host'ta üretilen tek kullanımlık PIN ile güven kaydı oluşturur.
pub fn pair_and_save(peer_text: Option<&str>, pin: &str) -> Result<(), String> {
    let peer = match peer_text {
        Some(text) => Some(text.parse::<PeerId>().map_err(|_| format!("geçersiz peer id: {text}"))?),
        None => None,
    };
    let runtime = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    runtime.block_on(async {
        let (endpoint, identity, trusted, pairing) = crate::identity::client_endpoint().await?;
        let discovered = match peer {
            Some(peer) => {
                // LAN adresleri biliniyorsa doğrudan vur — relay/discovery'ye
                // düşmek yerel ağda hem yavaş hem gereksiz (ffi: ip+port kalıbı)
                match discover_peer_lan(peer, 4).await {
                    Some(lan) => lan,
                    None => DiscoveredPeer::remote(peer),
                }
            }
            None => discover_host(8).await?,
        };
        // ffi kalıbı: eşleşme bağlantısı için trust policy'yi geçici aç —
        // aksi halde connect() henüz güvenilmeyen peer'i anında reddeder
        pairing.set_open(true);
        let connection = match tokio::time::timeout(
            std::time::Duration::from_secs(10),
            endpoint.connect(&discovered),
        )
        .await
        {
            Ok(Ok(conn)) => Ok(conn),
            Ok(Err(e)) => Err(format!("bağlantı kurulamadı: {e}")),
            Err(_) => Err("bağlantı kurulamadı: 10sn zaman aşımı".to_string()),
        };
        let device_name = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows PC".into());
        let connection = match connection {
            Ok(conn) => conn,
            Err(e) => {
                pairing.set_open(false);
                return Err(e);
            }
        };
        let outcome = riflo_net::client_pair(&connection, &identity, pin, &device_name).await
            .map_err(|e| format!("eşleşme hatası: {e}"));
        pairing.set_open(false);
        let outcome = outcome?;
        if outcome.accepted {
            let key = riflo_crypto::DevicePublicKey::from_bytes(connection.remote_peer().as_bytes())
                .map_err(|_| "uzak anahtar çözülemedi".to_string())?;
            trusted
                .trust_with_name(key, &outcome.host_name)
                .map_err(|e| format!("güven kaydı yazılamadı: {e}"))?;
            Ok(())
        } else {
            Err("PIN reddedildi — süresi dolmuş olabilir, host'ta yeni kod üretin".to_string())
        }
    })
}

/// setup'tan UI thread'e geçen kanal demeti.
struct ClientChannels {
    // endpoint'i yaşatmak ZORUNLU — iroh endpoint'i drop edince tüm bağlantıları
    // kapanır; pencere ömrünce yaşaması için kanal demetinde taşınır
    endpoint: riflo_net::RifloEndpoint,
    session: Arc<ClientSession>,
    // post-setup untrusted-close monitor'i için (asimetrik trust self-heal race)
    conn_probe: riflo_net::RifloConnection,
    trusted: Arc<riflo_crypto::TrustedPeers>,
    input_tx: tokio_mpsc::UnboundedSender<InputMessage>,
    monitor_tx: tokio_mpsc::UnboundedSender<u8>,
    monitor_count: Arc<std::sync::atomic::AtomicU32>,
    clip_tx: tokio_mpsc::UnboundedSender<ClipboardMessage>,
    frame_rx: std_mpsc::Receiver<Decoded>,
    remote_clip_rx: std_mpsc::Receiver<ClipboardMessage>,
}


/// Oturum monitör sayısı gözlemi — pipeline callback'i buraya yazar, UI okur.
/// Tek aktif oturum varsayımıyla static yeterli (kişisel kullanım senaryosu);
/// çoklu oturumda son yayın yapan host kazanır — UI zaten host başına gösterir.
static LAST_MONITOR_COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
pub static LAST_MONITORS: std::sync::Mutex<Vec<riflo_protocol::MonitorInfo>> = std::sync::Mutex::new(Vec::new());

pub fn monitor_count_for(_session: &Arc<ClientSession>) -> u8 {
    LAST_MONITOR_COUNT.load(std::sync::atomic::Ordering::Relaxed) as u8
}

/// mDNS'te belirli peer id'yi kısa timeout'la arar; bulunursa LAN adresli
/// DiscoveredPeer döner — bulunamazsa None (relay yoluna düşülecek).
async fn discover_peer_lan(peer: riflo_net::PeerId, timeout_secs: u64) -> Option<DiscoveredPeer> {
    let browser = riflo_net::MdnsBrowser::start().ok()?;
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(timeout_secs);
    loop {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            return None;
        }
        match tokio::time::timeout(remaining, browser.next_event()).await {
            Ok(Ok(riflo_net::BrowseEvent::Found(found))) => {
                if found.peer_id == peer {
                    return Some(found);
                }
            }
            Ok(Ok(_)) => continue,
            _ => return None,
        }
    }
}

/// LAN'da tek host bulana kadar mDNS dinler (timeout'lu). Kullanıcı peer id
/// vermediyse sıfır-yapılandırma akışı: ağda tek Riflo host'u varsa ona bağlanılır.
/// Birden fazla bulunursa ilki kullanılır — tek kullanıcılı ev ağı senaryosu.
async fn discover_host(timeout_secs: u64) -> Result<DiscoveredPeer, String> {
    let browser = riflo_net::MdnsBrowser::start()
        .map_err(|e| format!("ağ keşfi başlatılamadı: {e}"))?;
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(timeout_secs);
    loop {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            return Err("ağda Riflo host'u bulunamadı — host cihaz açık ve aynı ağda mı?".to_string());
        }
        match tokio::time::timeout(remaining, browser.next_event()).await {
            Ok(Ok(riflo_net::BrowseEvent::Found(peer))) => return Ok(peer),
            Ok(Ok(_)) => continue,
            Ok(Err(e)) => return Err(format!("keşif hatası: {e}")),
            Err(_) => return Err("ağda Riflo host'u bulunamadı — host cihaz açık ve aynı ağda mı?".to_string()),
        }
    }
}

/// Net tarafını kurar; UI thread kanallarını döner.
async fn setup(peer: Option<PeerId>) -> Result<ClientChannels, String> {
    let (endpoint, _identity, trusted, _pairing) = crate::identity::client_endpoint().await?;
    let discovered = match peer {
        Some(peer) => {
            // LAN adresleriyle doğrudan vur — relay/discovery yarışı yerel ağda
            // hem yavaş hem güvenilmez (bazı denemelerde bağlantı hiç kurulamıyordu)
            match discover_peer_lan(peer, 4).await {
                Some(lan) => lan,
                None => DiscoveredPeer::remote(peer),
            }
        }
        None => discover_host(8).await?,
    };
    // 10sn tavan: iroh default idle/hole-punch timeout'u 30sn+ — otomatik
    // reconnect zincirinin her denemesi bu kadar beklerse recovery dakikalara uzar.
    // LAN <1sn, relay hole-punch tipik 3-8sn; timeout'ta ust katman retry eder
    let connection = tokio::time::timeout(
        std::time::Duration::from_secs(10),
        endpoint.connect(&discovered),
    )
    .await
    .map_err(|_| "bağlantı kurulamadı (eşleşme var mı?): 10sn zaman aşımı".to_string())?
    .map_err(|e| format!("bağlantı kurulamadı (eşleşme var mı?): {e}"))?;
    let conn_probe = connection.clone();

    // fragment kanalı: tek keyframe burst'ü ~90+ fragment olabiliyor (100KB/1100B) —
    // 64 kapasite keyframe fragmentlerini try_send ile düşürüp frame'i hiç
    // tamamlanamaz hale getiriyordu (decode stall -> keyframe bekleme dongusu)
    let (video_tx, video_rx) = tokio_mpsc::channel(1024);
    let (audio_tx, audio_rx) = tokio_mpsc::channel(256);
    let dispatcher = Arc::new(DatagramDispatcher::start(connection.clone(), video_tx, audio_tx));

    // decode + render kanalı: kapasite 1, doluysa eski kare düşer (en yeni öncelikli)
    let (frame_tx, frame_rx) = std_mpsc::sync_channel::<Decoded>(1);
    // decoder tek dedicated thread'de yaşar — tokio multi-thread runtime'da task'lar
    // thread'ler arasında göçer ve COM apartment affinity bozulur; bozulunca decoder
    // input'u yutup hiç output üretmiyordu (izole replay tek thread'de kusursuz çalışıyor)
    let (wire_tx, wire_rx) = std_mpsc::sync_channel::<(u8, bool, i64, Vec<u8>)>(8);
    // webui'de wiretap bitstream'i dogrudan js/webcodecs'e tasir — native decode
    // thread'i bosa cpu yakar; egui'de tap hic kurulmaz, decode sart
    if crate::client::WIRE_TAP.get().is_none() {
        let frame_tx = Mutex::new(frame_tx);
        std::thread::spawn(move || {
            use riflo_host_win::DecodeCodec;
            let mut decoder: Option<SendDecoder> = None;
            let mut active_wire_codec = 1u8;
            while let Ok((wire, _key, ts_hns, bytes)) = wire_rx.recv() {
                let need_create = match (&decoder, DecodeCodec::from_wire(wire)) {
                    (None, _) => true,
                    (Some(_), Some(_)) => wire != active_wire_codec,
                    _ => false,
                };
                if need_create {
                    decoder = DecodeCodec::from_wire(wire)
                        .and_then(|c| MftDecoder::with_codec_sized(c, 640, 480).ok())
                        .map(SendDecoder);
                    if decoder.is_some() {
                        crate::shared::uilog(&format!("video: decoder olustu wire={wire} (dedicated thread)"));
                    }
                    active_wire_codec = wire;
                }
                let Some(dec) = decoder.as_mut().map(|d| &mut d.0) else { continue };
                match dec.decode(&bytes, ts_hns) {
                    Ok(frames) => {
                        static OK_COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                        let n = OK_COUNT.fetch_add(frames.len() as u32, std::sync::atomic::Ordering::Relaxed);
                        if !frames.is_empty() && n < 4 {
                        }
                        for frame in frames {
                            if let Ok(guard) = frame_tx.lock() {
                                let _ = guard.try_send(Decoded {
                                    nv12: frame.nv12,
                                    width: frame.width,
                                    height: frame.height,
                                });
                            }
                        }
                    }
                    Err(err) => {
                        static DEC_ERR: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                        if DEC_ERR.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 3 {
                            crate::shared::uilog(&format!("video: decode hatasi: {err}"));
                        }
                    }
                }
            }
        });
    }
    let frame_cb: riflo_net::FrameCallback = {
        Box::new(move |meta, bytes| {
            use riflo_protocol::Codec;

            let wire = match meta.codec {
                Codec::Hevc => 1u8,
                Codec::H264 => 3u8,
                _ => 1u8,
            };
            // decode dedicated thread'de — burada yalnızca kanala yazılır;
            // kanal doluysa düşür (gerçek zamanlı akışta backlog biriktirme)
            if let Some(tap) = WIRE_TAP.get() {
                tap(wire, meta.keyframe, meta.capture_ts_ns, bytes);
            }
            let _ = wire_tx.try_send((wire, meta.keyframe, meta.capture_ts_ns as i64 / 100, bytes.to_vec()));
        })
    };

    let (input_tx, mut input_rx) = tokio_mpsc::unbounded_channel::<InputMessage>();

    let (remote_clip_tx, remote_clip_rx) = std_mpsc::channel::<ClipboardMessage>();
    let clipboard_cb: riflo_net::ClipboardCallback = Box::new(move |message| {
        let _ = remote_clip_tx.send(message);
    });

    let monitor_count = Arc::new(std::sync::atomic::AtomicU32::new(0));
    let session = Arc::new(ClientSession::new(
        connection,
        Arc::clone(&dispatcher),
        ClientMediaPipeline {
            video_rx,
            audio_rx,
            frame_callback: frame_cb,
            cursor_callback: Box::new(|msg| {
                // uzak imlec konumu — paketlenmis atomik slota (x<<16|y); webui state
                // push'unda okunup canvas overlay'e yansir. yuksek frekansli cursor
                // eventlerini ui event kanalina tasimak flood yaratirdi — son konum yeterli
                use riflo_protocol::InputMessage as IM;
                match msg {
                    IM::CursorPosition { x, y } => {
                        CURSOR_POS.store(((x as u32) << 16) | y as u32, std::sync::atomic::Ordering::Relaxed);
                    }
                    IM::CursorBitmap { hash, hotspot_x, hotspot_y, width, height, rgba } => {
                        // bitmap cache'e yaz + aktif shape yap — host ref'ten once
                        // bitmap gonderir, client boylece hic cache miss yasamaz
                        if let Ok(mut guard) = CURSOR_SHAPES.lock() {
                            guard.bitmaps.insert(hash, CursorShapeData {
                                hotspot_x, hotspot_y, width, height, rgba,
                            });
                            // sinirsiz buyume olmasin — cursor cesidi pratikte <30
                            while guard.bitmaps.len() > 64 {
                                if let Some(oldest) = guard.bitmaps.keys().next().copied() {
                                    guard.bitmaps.remove(&oldest);
                                } else {
                                    break;
                                }
                            }
                            guard.active = Some(hash);
                            guard.generation = guard.generation.wrapping_add(1);
                        }
                    }
                    IM::CursorShapeRef { hash } => {
                        if let Ok(mut guard) = CURSOR_SHAPES.lock() {
                            if guard.bitmaps.contains_key(&hash) {
                                guard.active = Some(hash);
                                guard.generation = guard.generation.wrapping_add(1);
                            }
                            // cache miss: bitmap yeniden istenemez (protokolde istek yok) —
                            // host zaten her degisimde gonderiyor, bir sonrakinde duzelir
                        }
                    }
                    _ => {}
                }
            }),
            clipboard_callback: clipboard_cb,
            audio_pcm_callback: {
                let render_result = riflo_host_win::WasapiRender::new();
                if let Err(err) = &render_result {
                    crate::shared::uilog(&format!("ses: WASAPI render acilmadi: {err}"));
                }
                let mut render = render_result.ok().map(SendRender);
                Box::new(move |pcm: &[i16]| {
                    static AUDIO_FRAME_COUNT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
                    let n = AUDIO_FRAME_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
                    if n == 1 || n % 500 == 0 {
                        crate::shared::uilog(&format!("ses: pcm frame #{n} ({} ornek)", pcm.len()));
                    }
                    // mute'da underrun glitch'i yerine sessizlik yazilir
                    if let Some(render) = render.as_mut() {
                        let result = if AUDIO_MUTED.load(std::sync::atomic::Ordering::Relaxed) {
                            let zeros = vec![0i16; pcm.len()];
                            render.0.write_pcm(&zeros)
                        } else {
                            render.0.write_pcm(pcm)
                        };
                        if let Err(err) = result {
                            static ERR_COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                            if ERR_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 3 {
                                crate::shared::uilog(&format!("ses: write_pcm hatasi: {err}"));
                            }
                        }
                    }
                })
            },
            monitor_list_callback: {
                let count = Arc::clone(&monitor_count);
                Box::new(move |monitors: Vec<riflo_protocol::MonitorInfo>| {
                    count.store(monitors.len() as u32, std::sync::atomic::Ordering::Relaxed);
                    LAST_MONITOR_COUNT.store(monitors.len() as u32, std::sync::atomic::Ordering::Relaxed);
                    if let Ok(mut guard) = LAST_MONITORS.lock() {
                        *guard = monitors;
                    }
                    crate::shared::uilog("client: monitor listesi geldi");
                })
            },
        },
        ReassemblerConfig::default(),
    )
    .await
    .map_err(|e| {
        // asimetrik trust self-heal: host bizi untrusted reddettiyse stale trust
        // kaydını düşür (Swift tarafıyla parity) — sonraki deneme connect yerine
        // eşleştirme akışına yönlenir; kullanıcıya da açıkça söylenir
        if conn_probe.closed_as_untrusted() {
            if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(discovered.peer_id.as_bytes()) {
                let _ = trusted.revoke(&key);
            }
            "UNTRUSTED: host bu cihazı tanımıyor — yeniden eşleştirme gerekli (host yeniden kurulmuş veya trust kayıtları silinmiş olabilir)".to_string()
        } else {
            format!("oturum açılamadı: {e}")
        }
    })?);

    // istemci yetenekleri: HEVC+H264 decode, 120fps tavanı.
    // not: hevc decode "hardware kare yutuyor" sanılıyordu — asıl kök webui
    // keyframe-gate reconfigure bug'ıydı (hvcc async fetch sonrası _keySeen
    // resetlenmiyordu, decoder error loop'a giriyordu). fix sonrası hevc
    // sustained 60fps ölçüldü — hevc bandwidth/kalite avantajıyla geri açık.
    let _ = session
        .send_control(riflo_protocol::ControlMessage::Capabilities {
            capabilities: (1 << 0) | (1 << 4) | (1 << 7) | (1 << 8) | (1 << 10) | (1 << 11),
            max_fps: 120,
            max_width: 3840,
            max_height: 2160,
        })
        .await;

    // keyframe isteği: host encoder akış ortasında katılan istemciye keyframe
    // üretmez — istek gelmedikçe decoder hiç kare çözemez (macOS aynısını yapar).
    // ilk kare çözülene dek birkaç kez yinelenebilir; fazladan istek zararsız.
    tokio::spawn({
        let session = Arc::clone(&session);
        async move {
            for _ in 0..6 {
                if session
                    .send_control(riflo_protocol::ControlMessage::RequestKeyframe { stream_id: 0 })
                    .await
                    .is_err()
                {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(700)).await;
            }
        }
    });

    // girdi iletimi: unbounded kanal sıralamasını korur, UI thread hiç beklemez
    let (clip_out_tx, mut clip_out_rx) = tokio_mpsc::unbounded_channel::<ClipboardMessage>();
    tokio::spawn({
        let session = Arc::clone(&session);
        async move {
            while let Some(message) = clip_out_rx.recv().await {
                if session.send_clipboard(&message).await.is_err() {
                    break;
                }
            }
        }
    });
    let input_session = Arc::clone(&session);
    tokio::spawn(async move {
        while let Some(message) = input_rx.recv().await {
            if input_session.send_input(message).await.is_err() {
                break;
            }
        }
    });


    // sohbet: stdin satirlari karsiya gider, gelen mesajlar konsola yazilir.
    // windows-subsystem uygulamasi terminalden baslatildiginda stdin/stdout
    // devralinir; cift tikla baslatilirsa okuma thread'i sessizce cikar.
    session.set_chat_callback(Box::new(|text| {
        println!("uzaktan: {text}");
    }));
    let (chat_tx, mut chat_rx) = tokio_mpsc::unbounded_channel::<String>();
    tokio::spawn({
        let session = Arc::clone(&session);
        async move {
            while let Some(text) = chat_rx.recv().await {
                if session.send_chat(text).await.is_err() {
                    break;
                }
            }
        }
    });
    std::thread::spawn(move || {
        use std::io::BufRead;
        let stdin = std::io::stdin();
        for line in stdin.lock().lines() {
            let Ok(line) = line else { break };
            let text = line.trim().to_string();
            if !text.is_empty() && chat_tx.send(text).is_err() {
                break;
            }
        }
    });

    let (monitor_tx, mut monitor_rx) = tokio_mpsc::unbounded_channel::<u8>();
    tokio::spawn({
        let session = Arc::clone(&session);
        async move {
            while let Some(index) = monitor_rx.recv().await {
                if session.select_monitor(index).await.is_err() {
                    break;
                }
            }
        }
    });

    Ok(ClientChannels {
        endpoint,
        session,
        conn_probe,
        trusted,
        input_tx,
        monitor_tx,
        monitor_count,
        clip_tx: clip_out_tx,
        frame_rx,
        remote_clip_rx,
    })
}

fn run_window(channels: ClientChannels) {
    // bağlantı gözcüsü: hwnd henüz yok — kanalla alınır, kopma halinde pencere kapanır
    let (hwnd_tx, hwnd_rx) = std_mpsc::channel::<usize>();
    std::thread::spawn(move || {
        let Ok(hwnd_raw) = hwnd_rx.recv() else { return };
        let session = channels.session;
        loop {
            std::thread::sleep(std::time::Duration::from_secs(2));
            if session.connection().is_closed() {
                let reason = session.connection().close_reason_text();
                crate::shared::uilog(&format!("video: baglanti kapandi, pencere kapatiliyor — {reason}"));
                unsafe {
                    use windows::Win32::UI::WindowsAndMessaging::{PostMessageW, WM_CLOSE};
                    use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
                    let _ = PostMessageW(Some(HWND(hwnd_raw as *mut _)), WM_CLOSE, WPARAM(0), LPARAM(0));
                }
                break;
            }
        }
    });
    crate::shared::uilog("video: run_window basladi");
    unsafe {
        let class_name = w!("RifloClientWindow");
        let wc = WNDCLASSW {
            lpfnWndProc: Some(wndproc),
            lpszClassName: class_name,
            hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
            ..Default::default()
        };
        let atom = RegisterClassW(&wc);
        crate::shared::uilog(&format!("video: RegisterClassW atom={atom}"));

        let state = Box::new(WindowState {
            _endpoint: channels.endpoint,
            input_tx: channels.input_tx,
            monitor_tx: channels.monitor_tx,
            monitor_count: channels.monitor_count,
            monitor_current: std::sync::atomic::AtomicU32::new(0),
            clip_tx: channels.clip_tx,
            frame_rx: channels.frame_rx,
            remote_clip_rx: channels.remote_clip_rx,
            video_size: Mutex::new((0, 0)),
            renderer: Mutex::new(None),
            clipboard: Mutex::new(ClipboardSync::new()),
        });
        let state_ptr = Box::into_raw(state);

        let hwnd = CreateWindowExW(
            WINDOW_EX_STYLE::default(),
            class_name,
            w!("Riflo"),
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            1280,
            800,
            None,
            None,
            None,
            Some(state_ptr as *const _),
        );
        let hwnd = match hwnd {
            Ok(hwnd) if !hwnd.0.is_null() => hwnd,
            _ => {
                let err = windows::Win32::Foundation::GetLastError();
                crate::shared::uilog(&format!("video: CreateWindowExW BASARISIZ err={err:?}"));
                let _ = Box::from_raw(state_ptr);
                return;
            }
        };
        crate::shared::uilog(&format!("video: pencere yaratildi hwnd={:?}", hwnd.0));
        let _ = hwnd_tx.send(hwnd.0 as usize);

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).into() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        let _ = Box::from_raw(state_ptr);
    }
}

/// Pencere koordinatını uzak ekran (0-65535) normalize değerine çevirir —
/// letterbox hesabı render ile aynı oranda.
fn remote_point(x: i32, y: i32, client: RECT, video: (u32, u32)) -> Option<(i32, i32)> {
    let (vw, vh) = video;
    if vw == 0 || vh == 0 {
        return None;
    }
    let cw = (client.right - client.left) as f64;
    let ch = (client.bottom - client.top) as f64;
    if cw <= 0.0 || ch <= 0.0 {
        return None;
    }
    let scale = (cw / vw as f64).min(ch / vh as f64);
    let fit_w = vw as f64 * scale;
    let fit_h = vh as f64 * scale;
    let off_x = (cw - fit_w) / 2.0;
    let off_y = (ch - fit_h) / 2.0;
    let nx = (x as f64 - off_x) / fit_w;
    let ny = (y as f64 - off_y) / fit_h;
    if !(0.0..=1.0).contains(&nx) || !(0.0..=1.0).contains(&ny) {
        return None;
    }
    Some(((nx * 65535.0) as i32, (ny * 65535.0) as i32))
}

fn key_input(lparam: LPARAM, down: bool) -> Option<InputMessage> {
    let scancode = ((lparam.0 >> 16) & 0xff) as u16;
    let extended = (lparam.0 >> 24) & 1 == 1;
    let full = if extended { scancode | EXTENDED_FLAG } else { scancode };
    let usage = scancode_to_usage(full)?;
    Some(InputMessage::Key {
        usage_id: usage,
        action: if down { KeyAction::Down } else { KeyAction::Up },
    })
}

unsafe extern "system" fn wndproc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    unsafe {
        // WM_NCCREATE null kontrolünden ÖNCE işlenmeli — ilk mesajda userdata henüz
        // null'dır; önce kontrol edersek state hiç bağlanamaz ve tüm mesajlar
        // DefWindowProc'a düşer (pencere siyah kalıyordu — render zincirinin kök bug'ı)
        if msg == WM_NCCREATE {
            let create = lparam.0 as *const CREATESTRUCTW;
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, (*create).lpCreateParams as isize);
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        }
        let state_ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *const WindowState;
        if state_ptr.is_null() {
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        }
        let state = &*state_ptr;

        match msg {
            WM_PAINT | WM_TIMER => {
                static MSG_PROBE: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                let pn = MSG_PROBE.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                if pn < 4 {
                    crate::shared::uilog(&format!("video: wndproc paint/timer #{pn}"));
                }
                // bekleyen en yeni kareyi çiz — timer yoksa paint'te de dene
                let mut latest = None;
                while let Ok(frame) = state.frame_rx.try_recv() {
                    latest = Some(frame);
                }
                if latest.is_some() {
                    static FRAME_LOG_COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                    let n = FRAME_LOG_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    if n < 3 {
                        crate::shared::uilog(&format!("video: frame alindi #{n}"));
                    }
                }
                if let Some(frame) = latest {
                    *state.video_size.lock().unwrap() = (frame.width, frame.height);
                    let mut guard = state.renderer.lock().unwrap();
                    if guard.is_none() {
                        match D3D11Renderer::new(hwnd, frame.width, frame.height) {
                            Ok(renderer) => {
                                crate::shared::uilog(&format!("video: renderer olustu {}x{}", frame.width, frame.height));
                                guard.replace(renderer);
                            }
                            Err(err) => {
                                static RERR: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                                if RERR.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 2 {
                                    crate::shared::uilog(&format!("video: renderer HATA: {err}"));
                                }
                            }
                        }
                    }
                    if let Some(renderer) = guard.as_ref() {
                        if let Err(err) = renderer.render_nv12(&frame.nv12, frame.width, frame.height) {
                            static PERR: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                            if PERR.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 2 {
                                crate::shared::uilog(&format!("video: render_nv12 HATA: {err}"));
                            }
                        } else {
                            static POK: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                            if POK.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 2 {
                                crate::shared::uilog("video: render_nv12 OK — kare sunuldu");
                            }
                        }
                    }
                }
                // pano: uzaktan gelenleri uygula, yerel değişimi karşıya gönder
                while let Ok(message) = state.remote_clip_rx.try_recv() {
                    let content = match &message {
                        ClipboardMessage::Text(t) => Some(riflo_host_win::ClipboardContent::Text(t.clone())),
                        ClipboardMessage::ImagePng(b) => Some(riflo_host_win::ClipboardContent::Png(b.clone())),
                        _ => None,
                    };
                    if let Some(content) = content {
                        let _ = state.clipboard.lock().unwrap().apply_remote(&content);
                    }
                }
                if let Some(content) = state.clipboard.lock().unwrap().poll_local_change() {
                    let message = match content {
                        riflo_host_win::ClipboardContent::Text(t) => ClipboardMessage::Text(t),
                        riflo_host_win::ClipboardContent::Png(b) => ClipboardMessage::ImagePng(b),
                    };
                    let _ = state.clip_tx.send(message);
                }
                // sürekli akış için timer kurulu değilse kur
                let _ = SetTimer(Some(hwnd), 1, 16, None);
                if msg == WM_PAINT {
                    return DefWindowProcW(hwnd, msg, wparam, lparam);
                }
                return LRESULT(0);
            }
            WM_KEYDOWN | WM_SYSKEYDOWN | WM_KEYUP | WM_SYSKEYUP => {
                let down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
                // F8: sonraki monitöre geç — host'un yayınladığı çıkışlar arasında döner
                if down && wparam.0 == VK_F8.0 as usize {
                    let count = state.monitor_count.load(std::sync::atomic::Ordering::Relaxed);
                    if count > 1 {
                        let next = (state.monitor_current.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1) % count;
                        let _ = state.monitor_tx.send(next as u8);
                        println!("monitör {next}/{count}");
                    }
                    return LRESULT(0);
                }
                if let Some(input) = key_input(lparam, down) {
                    let _ = state.input_tx.send(input);
                }
                return LRESULT(0);
            }
            WM_MOUSEMOVE => {
                let mut client = RECT::default();
                let _ = GetClientRect(hwnd, &mut client);
                let x = (lparam.0 & 0xffff) as i16 as i32;
                let y = ((lparam.0 >> 16) & 0xffff) as i16 as i32;
                let video = *state.video_size.lock().unwrap();
                if let Some((nx, ny)) = remote_point(x, y, client, video) {
                    let _ = state.input_tx.send(InputMessage::MouseMove {
                        mode: MouseMoveMode::Absolute,
                        x: nx,
                        y: ny,
                    });
                }
                return LRESULT(0);
            }
            WM_LBUTTONDOWN | WM_LBUTTONUP | WM_RBUTTONDOWN | WM_RBUTTONUP | WM_MBUTTONDOWN
            | WM_MBUTTONUP => {
                let button = match msg {
                    WM_LBUTTONDOWN | WM_LBUTTONUP => MouseButton::Left,
                    WM_RBUTTONDOWN | WM_RBUTTONUP => MouseButton::Right,
                    _ => MouseButton::Middle,
                };
                let down = matches!(msg, WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN);
                if down {
                    let _ = SetCapture(hwnd);
                } else {
                    let _ = ReleaseCapture();
                }
                let _ = state.input_tx.send(InputMessage::MouseButton {
                    button,
                    action: if down { KeyAction::Down } else { KeyAction::Up },
                });
                return LRESULT(0);
            }
            WM_MOUSEWHEEL => {
                let delta = ((wparam.0 >> 16) as i16 as i32) / 12; // 120 = 1 satır → 1/10 satır birimi
                let _ = state.input_tx.send(InputMessage::Scroll { dx: 0, dy: delta as i16 });
                return LRESULT(0);
            }
            WM_MOUSEHWHEEL => {
                let delta = ((wparam.0 >> 16) as i16 as i32) / 12;
                let _ = state.input_tx.send(InputMessage::Scroll { dx: delta as i16, dy: 0 });
                return LRESULT(0);
            }
            WM_DESTROY => {
                PostQuitMessage(0);
                return LRESULT(0);
            }
            _ => DefWindowProcW(hwnd, msg, wparam, lparam),
        }
    }
}

// ---------- uzak dosya gezgini CLI ----------

async fn connect_raw(peer_text: Option<&str>) -> Result<riflo_net::RifloConnection, String> {
    let (endpoint, _identity, _trusted, _pairing) = crate::identity::client_endpoint().await?;
    let discovered = match peer_text {
        Some(text) => {
            let peer = text
                .parse::<PeerId>()
                .map_err(|_| format!("geçersiz peer id: {text}"))?;
            DiscoveredPeer::remote(peer)
        }
        None => discover_host(8).await?,
    };
    endpoint
        .connect(&discovered)
        .await
        .map_err(|e| format!("bağlantı kurulamadı: {e}"))
}

/// `riflo.exe browse [path] [peer]` — uzak klasörü listeler.
pub fn browse_command(path: Option<&str>, peer_text: Option<&str>) -> Result<(), String> {
    let runtime = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    runtime.block_on(async {
        let conn = connect_raw(peer_text).await?;
        let (path, entries) = riflo_net::request_directory(&conn, path.unwrap_or(""))
            .await
            .map_err(|e| format!("klasör listelenemedi: {e}"))?;
        println!("{path}");
        for entry in &entries {
            let kind = if entry.is_dir { "<dizin>" } else { "        " };
            println!("{kind} {:>12} {}", entry.size, entry.name);
        }
        Ok(())
    })
}

/// `riflo.exe pull <remote-path> [peer]` — uzak dosyayı geçerli klasöre indirir.
pub fn pull_command(remote: &str, peer_text: Option<&str>) -> Result<(), String> {
    let runtime = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    runtime.block_on(async {
        let conn = connect_raw(peer_text).await?;
        let name = std::path::Path::new(remote)
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .ok_or_else(|| "geçersiz uzak yol".to_string())?;
        let dest = std::env::current_dir().map_err(|e| e.to_string())?.join(&name);
        // pull yanıtı yeni bir offer stream'i olarak gelir — kendi accept
        // döngümüz hedefe otomatik kabul eder (test deseniyle aynı)
        let dest_for_offer = dest.clone();
        let pull_conn = conn.clone();
        let accept = tokio::spawn(async move {
            let offer: riflo_net::OfferCallback = Arc::new(move |incoming| {
                let target = dest_for_offer.clone();
                tokio::spawn(async move {
                    incoming.accept(target).await;
                });
            });
            let progress: riflo_net::RecvProgressCallback = Arc::new(|_, _, _, _| {});
            riflo_net::file_accept_loop(conn, offer, progress).await;
        });
        riflo_net::request_pull(&pull_conn, remote)
            .await
            .map_err(|e| format!("indirme isteği başarısız: {e}"))?;
        // dosya diske yazılana kadar bekle — boyut bilinmediği için içerik
        // yerine dosyanın var olup büyümesinin durmasına bakılır (30 sn üst sınır)
        let mut stable = 0;
        let mut last_len = u64::MAX;
        for _ in 0..300 {
            let len = std::fs::metadata(&dest).map(|m| m.len()).unwrap_or(u64::MAX);
            if len == last_len && len != u64::MAX {
                stable += 1;
                if stable >= 5 {
                    break;
                }
            } else {
                stable = 0;
                last_len = len;
            }
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
        accept.abort();
        if dest.exists() {
            println!("indi: {}", dest.display());
            Ok(())
        } else {
            Err("dosya alınamadı — uzak yol doğru mu?".to_string())
        }
    })
}

/// `riflo.exe push <local-file> [remote-dir] [peer]` — dosyayı uzak cihaza gönderir.
pub fn push_command(local: &str, dir: Option<&str>, peer_text: Option<&str>) -> Result<(), String> {
    let path = std::path::PathBuf::from(local);
    if !path.is_file() {
        return Err(format!("dosya yok: {local}"));
    }
    let runtime = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    runtime.block_on(async {
        let conn = connect_raw(peer_text).await?;
        riflo_net::send_file_into(
            &conn,
            &path,
            dir.unwrap_or(""),
            1,
            riflo_net::DEFAULT_RATE_LIMIT_BYTES_PER_SEC,
            None,
        )
        .await
        .map_err(|e| format!("gönderim başarısız: {e}"))?;
        println!("gönderildi: {local}");
        Ok(())
    })
}

/// UI'dan gelen bağlanma — kendi thread'inde çalışır, sonucu kanala bildirir.
/// Bağlanınca video penceresi açılır (mevcut akış); oturum handle'ı UI'a döner
/// ki kalite/monitör/sohbet ana pencereden yönetilebilsin.
/// egui-paylaşımlı bağlantı — video frame'leri native pencere yerine egui içinde
/// render edilir (macOS oturum mimarisi: video + overlay kontroller tek yüzeyde).
pub fn connect_shared(peer: PeerId, tx: std_mpsc::Sender<crate::shared::UiEvent>) {
    let peer_str = peer.to_string();
    std::thread::spawn(move || {
        let runtime = match tokio::runtime::Runtime::new() {
            Ok(rt) => rt,
            Err(err) => {
                let _ = tx.send(crate::shared::UiEvent::SessionFailed {
                    peer: peer_str,
                    error: err.to_string(),
                });
                return;
            }
        };
        match runtime.block_on(setup(Some(peer))) {
            Ok(channels) => {
                crate::shared::uilog("video: setup tamam — egui paylasimli mod");
                // asimetrik trust self-heal (post-setup race): host pairing-armed iken
                // untrusted close, session setup tamamlandıktan SONRA gelebilir — setup
                // error path'i bunu yakalayamaz. close'u poll'le; untrusted ise stale
                // trust'ı revoke edip typed SessionFailed düşür (webui re-pair açar).
                {
                    let conn_probe = channels.conn_probe.clone();
                    let trusted = channels.trusted.clone();
                    let tx_monitor = tx.clone();
                    let peer_monitor = peer_str.clone();
                    std::thread::spawn(move || {
                        while !conn_probe.is_closed() {
                            std::thread::sleep(std::time::Duration::from_millis(100));
                        }
                        if conn_probe.closed_as_untrusted() {
                            if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(conn_probe.remote_peer().as_bytes()) {
                                let _ = trusted.revoke(&key);
                            }
                            let _ = tx_monitor.send(crate::shared::UiEvent::SessionFailed {
                                peer: peer_monitor,
                                error: "UNTRUSTED: host bu cihazı tanımıyor — yeniden eşleştirme gerekli (host yeniden kurulmuş veya trust kayıtları silinmiş olabilir)".to_string(),
                            });
                        }
                    });
                }
                let session = Arc::clone(&channels.session);
                let frame_slot = crate::frameslot::new_shared_frame();
                let input_tx = channels.input_tx.clone();
                // frame forwarder: decode thread'in çıkışını egui paylaşım slotuna taşı
                {
                    let slot = frame_slot.clone();
                    let rx = channels.frame_rx;
                    std::thread::spawn(move || {
                        let mut seq = 0u64;
                        while let Ok(frame) = rx.recv() {
                            seq += 1;
                            if let Ok(mut guard) = slot.lock() {
                                *guard = Some(crate::frameslot::SharedFrame {
                                    nv12: frame.nv12,
                                    width: frame.width,
                                    height: frame.height,
                                    seq,
                                });
                            }
                        }
                    });
                }
                // clipboard pump — native wndproc'un görevini devralır:
                // yerel değişimleri uzağa, uzaktan gelenleri sisteme uygular
                {
                    let clip_tx = channels.clip_tx.clone();
                    let remote_clip_rx = channels.remote_clip_rx;
                    std::thread::spawn(move || {
                        let mut sync = riflo_host_win::ClipboardSync::new();
                        loop {
                            // uzaktan gelenleri uygula — wndproc'taki kanonik kalıp
                            while let Ok(message) = remote_clip_rx.try_recv() {
                                use riflo_protocol::ClipboardMessage as CM;
                                let content = match &message {
                                    CM::Text(t) => Some(riflo_host_win::ClipboardContent::Text(t.clone())),
                                    CM::ImagePng(b) => Some(riflo_host_win::ClipboardContent::Png(b.clone())),
                                    _ => None,
                                };
                                if let Some(content) = content {
                                    let _ = sync.apply_remote(&content);
                                }
                            }
                            // yerel değişimi uzağa gönder — pano paylasim ayari kapaliysa gonderilmez
                            // (macos "Panoyu paylaş" semantigi: kopyaladiginiz karşıya GIDER)
                            if let Some(content) = sync.poll_local_change() {
                                if crate::settings::get_bool("clipboard_sync", true) {
                                    use riflo_protocol::ClipboardMessage as CM;
                                    let message = match content {
                                        riflo_host_win::ClipboardContent::Text(t) => CM::Text(t),
                                        riflo_host_win::ClipboardContent::Png(b) => CM::ImagePng(b),
                                    };
                                    let _ = clip_tx.send(message);
                                }
                            }
                            std::thread::sleep(std::time::Duration::from_millis(350));
                        }
                    });
                }
                let _ = tx.send(crate::shared::UiEvent::SessionStarted {
                    peer: peer_str,
                    session,
                    frame_slot,
                    input_tx,
                });
                // runtime canlı kalmalı — bağlantı ömrünce; channels parçaları
                // zaten forwarder'a devredildi, endpoint runtime task'larında yaşıyor
                std::mem::forget(runtime);
                std::mem::forget(channels.endpoint);
            }
            Err(err) => {
                crate::shared::uilog(&format!("video: setup HATA: {err}"));
                let _ = tx.send(crate::shared::UiEvent::SessionFailed {
                    peer: peer_str,
                    error: err,
                });
            }
        }
    });
}



/// WebUI video yolu icin wire-bitstream tap'i: (codec_wire, keyframe, annexb_bytes).
/// yalnizca webui modu kurar; egui'de hic set edilmez, maliyeti yoktur.
/// uzak imlec shape cache — hash -> bitmap+hotspot. aktif shape hash'i
/// `active`; webui push loop generation degisimini dirty'e cevirir.
pub struct CursorShapeData {
    pub hotspot_x: i16,
    pub hotspot_y: i16,
    pub width: u16,
    pub height: u16,
    pub rgba: Vec<u8>,
}

pub struct CursorShapeCache {
    pub bitmaps: std::collections::HashMap<u64, CursorShapeData>,
    pub active: Option<u64>,
    pub generation: u64,
}

pub static CURSOR_SHAPES: std::sync::LazyLock<std::sync::Mutex<CursorShapeCache>> =
    std::sync::LazyLock::new(|| std::sync::Mutex::new(CursorShapeCache {
        bitmaps: std::collections::HashMap::new(),
        active: None,
        generation: 0,
    }));

/// mini base64 — bagimlilik eklememek icin (yalnizca cursor rgba tasimada kullanilir)
pub fn base64_encode(data: &[u8]) -> String {
    const T: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(data.len().div_ceil(3) * 4);
    for chunk in data.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = chunk.get(1).copied().unwrap_or(0) as u32;
        let b2 = chunk.get(2).copied().unwrap_or(0) as u32;
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(T[(n >> 18) as usize & 63] as char);
        out.push(T[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if chunk.len() > 2 { T[n as usize & 63] as char } else { '=' });
    }
    out
}

pub static AUDIO_MUTED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
/// uzak imlec son konumu — x<<16|y paketlenmis (wire normalize 0-65535)
pub static CURSOR_POS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);

pub static WIRE_TAP: std::sync::OnceLock<std::sync::Arc<dyn Fn(u8, bool, u64, &[u8]) + Send + Sync>> = std::sync::OnceLock::new();

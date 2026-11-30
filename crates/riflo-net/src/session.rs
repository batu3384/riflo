use std::sync::{Arc, Mutex};
use std::time::Duration;

use bytes::{Bytes, BytesMut};
use riflo_core::{AbrConfig, AbrController, CompletedFrame, ReassemblerConfig};
use riflo_protocol::{
    ClipboardAssembler, ClipboardMessage, Codec, ControlMessage, InputMessage, StreamKind,
    decode_input_message, encode_clipboard_frames, encode_input_frame,
};
use tokio::sync::{Mutex as AsyncMutex, mpsc};
use tokio::task::JoinHandle;

use crate::{
    DatagramDispatcher, EncoderControl, MediaReceiver, MediaSender, NetError, Result,
    RifloConnection, apply_control_message, apply_telemetry_capped, quality_caps, read_frame_into,
    recv_control_message, send_control_message, write_encoded_frame,
};

pub const CONTROL_STREAM_INTERVAL_MS: u64 = 150;
pub type SharedControlSend = Arc<AsyncMutex<iroh::endpoint::SendStream>>;
pub type FrameCallback = Box<dyn FnMut(CompletedFrame, &[u8]) + Send>;
pub type ClipboardCallback = Box<dyn FnMut(ClipboardMessage) + Send>;
pub type InputCallback = Box<dyn FnMut(InputMessage) + Send>;
pub type MonitorListCallback = Box<dyn FnMut(Vec<riflo_protocol::MonitorInfo>) + Send>;

/// Karşı tarafın ilan ettiği yetenekler — capabilities kontrol mesajı alındığında dolar.
/// Sohbet mesajı alıcısı — control stream'in içinde taşınır.
pub type ChatSlot = Arc<std::sync::Mutex<Option<Box<dyn FnMut(String) + Send>>>>;

pub type PeerCapabilities = Arc<std::sync::Mutex<Option<(u64, u16, u32, u32)>>>;

fn store_capabilities(
    slot: &PeerCapabilities,
    capabilities: u64,
    max_fps: u16,
    max_width: u32,
    max_height: u32,
) {
    if let Ok(mut guard) = slot.lock() {
        *guard = Some((capabilities, max_fps, max_width, max_height));
    }
}

pub struct HostSession {
    connection: RifloConnection,
    media_sender: Mutex<MediaSender>,
    audio_sender: Mutex<crate::AudioSender>,
    input_send: AsyncMutex<iroh::endpoint::SendStream>,
    clipboard_send: AsyncMutex<iroh::endpoint::SendStream>,
    control_send: SharedControlSend,
    peer_capabilities: PeerCapabilities,
    chat_slot: ChatSlot,
    tasks: Vec<JoinHandle<()>>,
}

impl HostSession {
    pub async fn new(
        connection: RifloConnection,
        encoder: Arc<dyn EncoderControl>,
        input_callback: InputCallback,
        clipboard_callback: ClipboardCallback,
        fragment_payload: usize,
        mut monitor_callback: Box<dyn FnMut(u8) + Send>,
        device_name: &str,
    ) -> Result<Self> {
        let (control_kind, control_send, mut control_recv) = connection.accept_bi_stream().await?;
        if control_kind != StreamKind::Control {
            return Err(NetError::StreamOpen(
                "expected control stream first".to_string(),
            ));
        }
        let (input_kind, input_send, mut input_recv) = connection.accept_bi_stream().await?;
        if input_kind != StreamKind::Input {
            return Err(NetError::StreamOpen(
                "expected input stream second".to_string(),
            ));
        }
        let (clipboard_kind, clipboard_send, mut clipboard_recv) =
            connection.accept_bi_stream().await?;
        if clipboard_kind != StreamKind::Clipboard {
            return Err(NetError::StreamOpen(
                "expected clipboard stream third".to_string(),
            ));
        }
        let control_send: SharedControlSend = Arc::new(AsyncMutex::new(control_send));
        // session acknowledgement: client'a application-level kabulün kanıtı olarak
        // ilk control mesajı Hello gönderilir. client ack olmadan success dönmez —
        // pairing-armed/untrusted close artık sahte connect pass üretemez.
        // cihaz adı protokol sınırına kırpılır — aksi halde uzun isim encode hatasıyla
        // oturumun hiç kurulamamasına yol açardı (yeni failure mode olurdu)
        let hello_name: String = {
            let mut end = device_name.len().min(riflo_protocol::MAX_DEVICE_NAME_LEN);
            while !device_name.is_char_boundary(end) {
                end -= 1;
            }
            device_name[..end].to_owned()
        };
        {
            let mut guard = control_send.lock().await;
            send_control_message(
                &mut guard,
                &ControlMessage::Hello {
                    capabilities: riflo_protocol::CAP_HOST,
                    device_name: hello_name,
                },
            )
            .await?;
        }
        let peer_capabilities: PeerCapabilities = Arc::new(std::sync::Mutex::new(None));
        let capabilities_slot = Arc::clone(&peer_capabilities);
        let chat_slot: ChatSlot = Arc::new(std::sync::Mutex::new(None));
        let chat_slot_task = Arc::clone(&chat_slot);

        let mut tasks = Vec::new();
        tasks.push(tokio::spawn(async move {
            let mut abr = AbrController::new(AbrConfig::default());
            // kalite profili tavanları: ABR kararları bu sınırlar içinde uygulanır
            let mut bitrate_cap = u32::MAX;
            let mut fps_cap = u16::MAX;
            let mut scratch = Vec::new();
            loop {
                let message = match recv_control_message(&mut control_recv, &mut scratch).await {
                    Ok(message) => message,
                    Err(_) => break,
                };
                match message {
                    ControlMessage::QualityProfile { profile } => {
                        encoder.set_quality(profile.as_u8());
                        let (cap, fps) = quality_caps(profile);
                        bitrate_cap = cap;
                        fps_cap = fps;
                        // mevcut hedefleri de tavan içine çek — sonraki telemetriyi beklemeden
                        let current = abr.current_bitrate();
                        if current > cap {
                            encoder.set_target_bitrate(cap);
                        }
                        let current_fps = abr.current_fps();
                        if current_fps > fps {
                            encoder.set_target_fps(fps);
                        }
                    }
                    ControlMessage::Telemetry(snapshot) => {
                        apply_telemetry_capped(
                            &snapshot,
                            &mut abr,
                            &encoder,
                            Duration::from_millis(CONTROL_STREAM_INTERVAL_MS),
                            bitrate_cap,
                            fps_cap,
                        );
                    }
                    ControlMessage::RequestKeyframe { stream_id } => {
                        apply_control_message(
                            &ControlMessage::RequestKeyframe { stream_id },
                            &encoder,
                        );
                    }
                    ControlMessage::SelectMonitor { monitor_id } => {
                        monitor_callback(monitor_id);
                    }
                    ControlMessage::Chat { text } => {
                        if let Ok(mut guard) = chat_slot_task.lock() {
                            if let Some(callback) = guard.as_mut() {
                                callback(text);
                            }
                        }
                    }
                    ControlMessage::Capabilities {
                        capabilities,
                        max_fps,
                        max_width,
                        max_height,
                    } => {
                        store_capabilities(
                            &capabilities_slot,
                            capabilities,
                            max_fps,
                            max_width,
                            max_height,
                        );
                    }
                    ControlMessage::Disconnect { .. } => break,
                    _ => {}
                }
            }
        }));
        tasks.push(tokio::spawn(async move {
            let mut input_callback = input_callback;
            let mut scratch = Vec::new();
            loop {
                let header = match read_frame_into(&mut input_recv, &mut scratch).await {
                    Ok(header) => header,
                    Err(_) => break,
                };
                if let Ok(message) =
                    decode_input_message(header.message_type, &scratch[..header.payload_len])
                {
                    input_callback(message);
                }
            }
        }));

        tasks.push(tokio::spawn(async move {
            let mut clipboard_callback = clipboard_callback;
            let mut scratch = Vec::new();
            let mut assembler = ClipboardAssembler::new();
            loop {
                let header = match read_frame_into(&mut clipboard_recv, &mut scratch).await {
                    Ok(header) => header,
                    Err(_) => break,
                };
                if let Ok(Some(message)) =
                    assembler.push(header.message_type, &scratch[..header.payload_len])
                {
                    clipboard_callback(message);
                }
            }
        }));

        Ok(Self {
            connection,
            media_sender: Mutex::new(MediaSender::new(fragment_payload)?),
            audio_sender: Mutex::new(crate::AudioSender::new()?),
            input_send: AsyncMutex::new(input_send),
            clipboard_send: AsyncMutex::new(clipboard_send),
            control_send,
            peer_capabilities,
            chat_slot,
            tasks,
        })
    }

    pub fn send_audio_pcm(&self, pcm: &[i16]) -> Result<usize> {
        let mut guard = self
            .audio_sender
            .lock()
            .map_err(|_| NetError::DispatcherPoisoned)?;
        guard.send_pcm(&self.connection, pcm)
    }

    pub async fn send_clipboard(&self, message: &ClipboardMessage) -> Result<()> {
        let frames = encode_clipboard_frames(message)?;
        let mut guard = self.clipboard_send.lock().await;
        for frame in &frames {
            write_encoded_frame(&mut guard, frame).await?;
        }
        Ok(())
    }

    pub fn send_video_frame(
        &self,
        payload: &[u8],
        capture_ts_ns: u64,
        codec: Codec,
        stream_id: u8,
        keyframe: bool,
    ) -> Result<u16> {
        let mut sender = self
            .media_sender
            .lock()
            .map_err(|_| NetError::DispatcherPoisoned)?;
        sender.send_frame(
            &self.connection,
            payload,
            capture_ts_ns,
            codec,
            stream_id,
            keyframe,
        )
    }

    pub async fn send_cursor_update(&self, message: InputMessage) -> Result<()> {
        let mut wire = BytesMut::new();
        encode_input_frame(&message, &mut wire)?;
        let mut guard = self.input_send.lock().await;
        write_encoded_frame(&mut guard, &wire).await
    }

    /// Sohbet mesajı alındığında çağrılır — oturum kurulduktan sonra da değiştirilebilir.
    pub fn set_chat_callback(&self, callback: Box<dyn FnMut(String) + Send>) {
        if let Ok(mut guard) = self.chat_slot.lock() {
            *guard = Some(callback);
        }
    }

    pub async fn send_chat(&self, text: String) -> Result<()> {
        self.send_control(ControlMessage::Chat { text }).await
    }

    pub async fn send_control(&self, message: ControlMessage) -> Result<()> {
        let mut guard = self.control_send.lock().await;
        send_control_message(&mut guard, &message).await
    }

    pub const fn connection(&self) -> &RifloConnection {
        &self.connection
    }

    /// Karşı tarafın ilan ettiği yetenekler — capabilities mesajı gelene kadar `None`.
    pub fn peer_capabilities(&self) -> Option<(u64, u16, u32, u32)> {
        self.peer_capabilities.lock().ok().and_then(|guard| *guard)
    }

    /// Oturumu kapat: task'leri abort eder ve QUIC connection'ı kapatır.
    /// `&self` — Arc içinden çağrılabilir; abort/close idempotent, çift çağrı zararsız.
    pub fn shutdown(&self) {
        for task in &self.tasks {
            task.abort();
        }
        self.connection.close(0, b"shutdown");
    }
}

pub struct ClientSession {
    connection: RifloConnection,
    audio_sender: Mutex<crate::AudioSender>,
    input_send: AsyncMutex<iroh::endpoint::SendStream>,
    clipboard_send: AsyncMutex<iroh::endpoint::SendStream>,
    control_send: SharedControlSend,
    peer_capabilities: PeerCapabilities,
    peer_device_name: Option<String>,
    chat_slot: ChatSlot,
    tasks: Vec<JoinHandle<()>>,
}

/// Host'un session ack (Hello) göndermesi için tanınan süre — bu sürede Hello
/// gelmezse host ya sessiz/stuck ya da ack bilmeyen bir uç; bağlı sanmak yanlış.
/// 35sn: require-approval akışında host kullanıcı onayını 30sn bekleyebilir —
/// ack timeout onay penceresinden kısa olsaydı geç onaylanan bağlantı client
/// tarafında timeout'a düşerdi (5sn ilk denemede bu regression'ı üretiyordu).
/// Normal ve untrusted-close akışlarında yanıt ms içinde geldiğinden uzun
/// timeout yalnızca gerçek sessiz-host patolojisinde devreye girer.
pub const SESSION_ACK_TIMEOUT: Duration = Duration::from_secs(35);

/// Testlerin uzun default'u beklememesi için env override — ms cinsinden.
/// Production'da set edilmez; `session_ack_timeout()` üzerinden okunur.
fn session_ack_timeout() -> Duration {
    if let Ok(ms) = std::env::var("RIFLO_SESSION_ACK_TIMEOUT_MS") {
        if let Ok(ms) = ms.parse::<u64>() {
            return Duration::from_millis(ms);
        }
    }
    SESSION_ACK_TIMEOUT
}

pub struct ClientMediaPipeline {
    pub video_rx: mpsc::Receiver<Bytes>,
    pub audio_rx: mpsc::Receiver<Bytes>,
    pub frame_callback: FrameCallback,
    pub cursor_callback: InputCallback,
    pub clipboard_callback: ClipboardCallback,
    pub audio_pcm_callback: crate::AudioPcmCallback,
    pub monitor_list_callback: MonitorListCallback,
}

impl ClientSession {
    pub async fn new(
        connection: RifloConnection,
        dispatcher: Arc<DatagramDispatcher>,
        pipeline: ClientMediaPipeline,
        reassembler_config: ReassemblerConfig,
    ) -> Result<Self> {
        let ClientMediaPipeline {
            mut video_rx,
            mut audio_rx,
            mut frame_callback,
            cursor_callback,
            clipboard_callback,
            audio_pcm_callback,
            mut monitor_list_callback,
        } = pipeline;
        // fragment wire boyutu (1100 payload + 24 header) negotiated datagram limitini
        // asarsa video sessiz blackhole'a duser — session start'ta gorunur log birak
        if let Some(max_size) = connection.max_datagram_size() {
            let wire_size = 1100 + 24;
            if max_size < wire_size {
                crate::log_line!(
                    "riflo-net: UYARI negotiated max datagram {max_size} < fragment wire {wire_size} — video delivery imkansız"
                );
            }
        }
        let (control_send, mut control_recv) = connection
            .open_bi_stream(StreamKind::Control)
            .await
            .map_err(|err| close_aware_error(&connection, err))?;
        let (input_send, mut input_recv) = connection
            .open_bi_stream(StreamKind::Input)
            .await
            .map_err(|err| close_aware_error(&connection, err))?;
        let (clipboard_send, mut clipboard_recv) = connection
            .open_bi_stream(StreamKind::Clipboard)
            .await
            .map_err(|err| close_aware_error(&connection, err))?;
        let control_send: SharedControlSend = Arc::new(AsyncMutex::new(control_send));

        // session acknowledgement bekleme: host uygulama katmanının kabulünün tek
        // kanıtı Hello control mesajı. stream açılımı tek başına success sayılamaz —
        // pairing-armed host untrusted client'ı görüp CONNECTION_CLOSE_AUTH_FAILURE
        // ile kapatabilir ve bu close stream kurulumundan sonra ulaşır; ack'siz
        // success dönmek sahte CONNECT PASS üretiyordu. ack beklerken gelen diğer
        // mesajlar (MonitorList vs.) düşürülmez — receive task'a devredilir.
        let mut early_messages: Vec<ControlMessage> = Vec::new();
        let mut ack_scratch = Vec::new();
        let ack_wait = async {
            loop {
                match recv_control_message(&mut control_recv, &mut ack_scratch).await {
                    Ok(ControlMessage::Hello {
                        capabilities,
                        device_name,
                    }) => break Ok((capabilities, device_name)),
                    Ok(other) => early_messages.push(other),
                    Err(err) => break Err(err),
                }
            }
        };
        let (host_caps, host_name) = match tokio::time::timeout(session_ack_timeout(), ack_wait).await
        {
            Ok(Ok(ack)) => ack,
            Ok(Err(err)) => return Err(close_aware_error(&connection, err)),
            Err(_) => {
                // timeout'a düşmeden hemen önce inmiş bir close varsa onu raporla —
                // auth failure timeout'tan daha bilgilendirici
                return Err(close_aware_error(&connection, NetError::SessionAckTimeout));
            }
        };
        crate::log_line!("riflo-net: host oturum onayı alındı — {host_name} (caps {host_caps:#x})");
        let peer_capabilities: PeerCapabilities = Arc::new(std::sync::Mutex::new(None));
        let capabilities_slot = Arc::clone(&peer_capabilities);
        let chat_slot: ChatSlot = Arc::new(std::sync::Mutex::new(None));
        let chat_slot_task = Arc::clone(&chat_slot);

        let mut tasks = Vec::new();
        {
            let control = Arc::clone(&control_send);
            tasks.push(tokio::spawn(async move {
                let mut receiver = MediaReceiver::new(reassembler_config);
                let mut expired_check = tokio::time::interval(Duration::from_millis(50));
                loop {
                    tokio::select! {
                        datagram = video_rx.recv() => {
                            let Some(datagram) = datagram else { break };
                            let now = now_ns();
                            match receiver.process_datagram(&datagram, now) {
                                Ok(Some(slot)) => {
                                    if let (Ok(meta), Ok(bytes)) = (
                                        receiver.completed_frame(slot),
                                        receiver.frame_bytes(slot),
                                    ) {
                                        frame_callback(meta, bytes);
                                    }
                                    let _ = receiver.release_slot(slot);
                                }
                                Ok(None) => {}
                                // parse/validation hatalari sessizce yutuluyordu — header mismatch
                                // veya slot exhaustion total frame loss uretirken hic iz birakmiyordu
                                Err(err) => {
                                    static PARSE_ERR_COUNT: std::sync::atomic::AtomicU64 =
                                        std::sync::atomic::AtomicU64::new(0);
                                    let n = PARSE_ERR_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                                    if n < 10 || n % 1000 == 0 {
                                        crate::log_line!("riflo-net: video fragment reassembly hatası #{n}: {err}");
                                    }
                                }
                            }
                        }
                        _ = expired_check.tick() => {
                            let expired = receiver.scan_expired(now_ns());
                            if !expired.is_empty() {
                                let mut guard = control.lock().await;
                                let _ = send_control_message(
                                    &mut guard,
                                    &ControlMessage::RequestKeyframe { stream_id: 0 },
                                )
                                .await;
                            }
                        }
                    }
                }
            }));
        }
        tasks.push(tokio::spawn(async move {
            let mut scratch = Vec::new();
            // ack bekleme aşamasında gelen mesajlar önce işlenir — düşürme yok
            let mut pending = early_messages.into_iter();
            loop {
                let message = if let Some(early) = pending.next() {
                    early
                } else {
                    match recv_control_message(&mut control_recv, &mut scratch).await {
                        Ok(message) => message,
                        Err(_) => break,
                    }
                };
                match message {
                    ControlMessage::MonitorList { monitors } => {
                        monitor_list_callback(monitors);
                    }
                    ControlMessage::Capabilities {
                        capabilities,
                        max_fps,
                        max_width,
                        max_height,
                    } => {
                        store_capabilities(
                            &capabilities_slot,
                            capabilities,
                            max_fps,
                            max_width,
                            max_height,
                        );
                    }
                    ControlMessage::Chat { text } => {
                        if let Ok(mut guard) = chat_slot_task.lock() {
                            if let Some(callback) = guard.as_mut() {
                                callback(text);
                            }
                        }
                    }
                    ControlMessage::Disconnect { .. } => break,
                    _ => {}
                }
            }
        }));
        {
            let control = Arc::clone(&control_send);
            tasks.push(tokio::spawn(async move {
                let mut reporter = crate::TelemetryReporter::new();
                let mut interval =
                    tokio::time::interval(Duration::from_millis(CONTROL_STREAM_INTERVAL_MS));
                loop {
                    interval.tick().await;
                    let snapshot = reporter
                        .measure(&dispatcher, Duration::from_millis(500))
                        .await;
                    if snapshot.rtt_us.is_none() && snapshot.loss_permille.is_none() {
                        continue;
                    }
                    let mut guard = control.lock().await;
                    if send_control_message(&mut guard, &ControlMessage::Telemetry(snapshot))
                        .await
                        .is_err()
                    {
                        break;
                    }
                }
            }));
        }
        tasks.push(tokio::spawn(async move {
            let mut cursor_callback = cursor_callback;
            let mut scratch = Vec::new();
            loop {
                let header = match read_frame_into(&mut input_recv, &mut scratch).await {
                    Ok(header) => header,
                    Err(_) => break,
                };
                if let Ok(message) =
                    decode_input_message(header.message_type, &scratch[..header.payload_len])
                {
                    cursor_callback(message);
                }
            }
        }));
        tasks.push(tokio::spawn(async move {
            let mut player = match crate::AudioPlayer::new(3) {
                Ok(player) => player,
                Err(_) => return,
            };
            let mut audio_pcm_callback = audio_pcm_callback;
            let mut playout = tokio::time::interval(Duration::from_millis(20));
            loop {
                tokio::select! {
                    datagram = audio_rx.recv() => {
                        let Some(datagram) = datagram else { break };
                        let now_us = (now_ns() / 1_000) as i64;
                        let _ = player.insert_datagram(&datagram, now_us);
                    }
                    _ = playout.tick() => {
                        let pcm = player.pop_playout();
                        if !pcm.is_empty() {
                            audio_pcm_callback(pcm);
                        }
                    }
                }
            }
        }));
        tasks.push(tokio::spawn(async move {
            let mut clipboard_callback = clipboard_callback;
            let mut scratch = Vec::new();
            let mut assembler = ClipboardAssembler::new();
            loop {
                let header = match read_frame_into(&mut clipboard_recv, &mut scratch).await {
                    Ok(header) => header,
                    Err(_) => break,
                };
                if let Ok(Some(message)) =
                    assembler.push(header.message_type, &scratch[..header.payload_len])
                {
                    clipboard_callback(message);
                }
            }
        }));
        Ok(Self {
            connection,
            audio_sender: Mutex::new(crate::AudioSender::new()?),
            input_send: AsyncMutex::new(input_send),
            clipboard_send: AsyncMutex::new(clipboard_send),
            control_send,
            peer_capabilities,
            peer_device_name: Some(host_name),
            chat_slot,
            tasks,
        })
    }

    pub fn send_audio_pcm(&self, pcm: &[i16]) -> Result<usize> {
        let mut guard = self
            .audio_sender
            .lock()
            .map_err(|_| NetError::DispatcherPoisoned)?;
        guard.send_pcm(&self.connection, pcm)
    }

    pub async fn send_clipboard(&self, message: &ClipboardMessage) -> Result<()> {
        let frames = encode_clipboard_frames(message)?;
        let mut guard = self.clipboard_send.lock().await;
        for frame in &frames {
            write_encoded_frame(&mut guard, frame).await?;
        }
        Ok(())
    }

    pub async fn send_input(&self, message: InputMessage) -> Result<()> {
        let mut wire = BytesMut::new();
        encode_input_frame(&message, &mut wire)?;
        let mut guard = self.input_send.lock().await;
        write_encoded_frame(&mut guard, &wire).await
    }

    pub async fn select_monitor(&self, monitor_id: u8) -> Result<()> {
        let mut guard = self.control_send.lock().await;
        send_control_message(&mut guard, &ControlMessage::SelectMonitor { monitor_id }).await
    }

    pub async fn send_quality_profile(&self, profile: riflo_protocol::Quality) -> Result<()> {
        let mut guard = self.control_send.lock().await;
        send_control_message(&mut guard, &ControlMessage::QualityProfile { profile }).await
    }

    pub async fn request_keyframe(&self) -> Result<()> {
        let mut guard = self.control_send.lock().await;
        send_control_message(
            &mut guard,
            &ControlMessage::RequestKeyframe { stream_id: 0 },
        )
        .await
    }

    /// Sohbet mesajı alındığında çağrılır — oturum kurulduktan sonra da değiştirilebilir.
    pub fn set_chat_callback(&self, callback: Box<dyn FnMut(String) + Send>) {
        if let Ok(mut guard) = self.chat_slot.lock() {
            *guard = Some(callback);
        }
    }

    pub async fn send_chat(&self, text: String) -> Result<()> {
        self.send_control(ControlMessage::Chat { text }).await
    }

    pub async fn send_control(&self, message: ControlMessage) -> Result<()> {
        let mut guard = self.control_send.lock().await;
        send_control_message(&mut guard, &message).await
    }

    pub const fn connection(&self) -> &RifloConnection {
        &self.connection
    }

    /// Karşı tarafın ilan ettiği yetenekler — capabilities mesajı gelene kadar `None`.
    pub fn peer_capabilities(&self) -> Option<(u64, u16, u32, u32)> {
        self.peer_capabilities.lock().ok().and_then(|guard| *guard)
    }

    /// Host'un session ack (Hello) ile ilan ettiği cihaz adı — kurulum ack'siz
    /// success dönmediğinden bağlı oturumda her zaman `Some`.
    pub fn peer_device_name(&self) -> Option<String> {
        self.peer_device_name.clone()
    }

    /// Oturumu kapat: task'leri abort eder ve QUIC connection'ı kapatır.
    /// `&self` — Arc içinden çağrılabilir; abort/close idempotent, çift çağrı zararsız.
    pub fn shutdown(&self) {
        for task in &self.tasks {
            task.abort();
        }
        self.connection.close(0, b"shutdown");
    }
}

/// Oturum kurulum hatasını close reason'a göre sınıflandırır — untrusted
/// auth-failure close'u typed döner (self-heal ayırt edebilsin), diğer close'lar
/// reason text'iyle typed `ClosedBeforeAck` olur. Close yoksa orijinal hata korunur.
/// Hem stream-open hem ack-bekleme aşamasında uygulanır: pairing-armed host'un
/// close'u client kurulumunun herhangi bir noktasında düşebilir.
fn close_aware_error(connection: &RifloConnection, err: NetError) -> NetError {
    if connection.closed_as_untrusted() {
        return NetError::HostRejectedUntrusted;
    }
    if connection.closed_without_approval() {
        return NetError::HostApprovalNotGranted;
    }
    if connection.is_closed() {
        return NetError::ClosedBeforeAck(connection.close_reason_text());
    }
    err
}

fn now_ns() -> u64 {
    crate::monotonic_time_ns()
}

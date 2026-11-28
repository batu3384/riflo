//! Windows host oturum orkestrasyonu — capture→encode→net ve input injection zinciri.
//! DXGI/MFT çağrıları thread-affine olduğundan özel capture thread'i kullanılır;
//! `send_video_frame` senkron olduğu için oturuma doğrudan beslenir.

use std::sync::atomic::{AtomicBool, AtomicU16, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use riflo_net::{EncoderControl, HostSession};
use riflo_protocol::InputMessage;

use crate::capture::DxgiCapture;
use crate::clipboard::ClipboardSync;
use crate::encode::{EncoderConfig, MftEncoder};
use crate::inject::InputInjector;
use crate::{HostError, Result};

/// MFT encoder için çalışma zamanı kontrol köprüsü.
/// shortcut: MFT bitrate/fps çalışma zamanı güncellemesi ICodecAPI gerektirir — şu an
/// değerler saklanıyor ve sonraki keyframe'de encoder yeniden yapılandırılacak;
/// keyframe isteği MFT'de zorlanamaz, bir sonraki GOP sınırında doğal keyframe gelir.
pub struct MftEncoderControl {
    bitrate: AtomicU32,
    fps: AtomicU16,
    keyframe_pending: AtomicBool,
}

impl MftEncoderControl {
    pub fn new(initial_bitrate: u32, initial_fps: u16) -> Self {
        Self {
            bitrate: AtomicU32::new(initial_bitrate),
            fps: AtomicU16::new(initial_fps),
            keyframe_pending: AtomicBool::new(false),
        }
    }

    pub fn current_config(&self, width: u32, height: u32) -> EncoderConfig {
        EncoderConfig {
            width,
            height,
            bitrate: self.bitrate.load(Ordering::Relaxed),
            fps: u32::from(self.fps.load(Ordering::Relaxed)),
        }
    }

    pub fn take_keyframe_pending(&self) -> bool {
        self.keyframe_pending.swap(false, Ordering::Relaxed)
    }
}

impl EncoderControl for MftEncoderControl {
    fn set_target_bitrate(&self, bitrate: u32) {
        self.bitrate.store(bitrate, Ordering::Relaxed);
    }

    fn set_target_fps(&self, fps: u16) {
        self.fps.store(fps, Ordering::Relaxed);
    }

    fn request_keyframe(&self) {
        self.keyframe_pending.store(true, Ordering::Relaxed);
    }
}

/// Input mesajlarını InputInjector'a çeviren köprü — Send + Sync gereksinimini karşılar.
pub struct InjectionBridge {
    injector: Mutex<InputInjector>,
}

impl Default for InjectionBridge {
    fn default() -> Self {
        Self::new()
    }
}

impl InjectionBridge {
    pub fn new() -> Self {
        Self {
            injector: Mutex::new(InputInjector::new()),
        }
    }

    pub fn handle(&self, message: InputMessage) {
        let Ok(injector) = self.injector.lock() else {
            return;
        };
        let result = match message {
            InputMessage::Key { usage_id, action } => {
                injector.inject_key(usage_id, matches!(action, riflo_protocol::KeyAction::Down))
            }
            InputMessage::MouseMove { mode, x, y } => match mode {
                riflo_protocol::MouseMoveMode::Absolute => {
                    injector.inject_mouse_move_absolute(x, y)
                }
                riflo_protocol::MouseMoveMode::Relative => {
                    injector.inject_mouse_move_relative(x, y)
                }
            },
            InputMessage::MouseButton { button, action } => {
                let index = match button {
                    riflo_protocol::MouseButton::Left => 0,
                    riflo_protocol::MouseButton::Right => 1,
                    riflo_protocol::MouseButton::Middle => 2,
                    riflo_protocol::MouseButton::X1 => 3,
                    riflo_protocol::MouseButton::X2 => 4,
                };
                injector
                    .inject_mouse_button(index, matches!(action, riflo_protocol::KeyAction::Down))
            }
            InputMessage::Scroll { dx, dy } => injector.inject_scroll(dx, dy),
            // imleç geri bildirimi host→client yönüdür — host'ta inject edilmez
            InputMessage::CursorPosition { .. }
            | InputMessage::CursorShapeRef { .. }
            | InputMessage::CursorBitmap { .. } => Ok(()),
        };
        if result.is_err() {
            // enjeksiyon hatası oturumu düşürmemeli — input kaybı keyframe ile telafi edilebilir değil
            // ama kullanıcı deneyimi açısından sessiz devam daha doğru
        }
    }
}

/// Encoder örneği + o örneğe ait parameter-set cache'i.
/// SPS çözünürlük/profil taşıdığı için cache hiçbir zaman global değildir;
/// her rebuild generation artırır ve eski setleri yapısal olarak invalidate eder.
struct EncoderState {
    encoder: MftEncoder,
    width: u32,
    height: u32,
    generation: u64,
    param_sets: crate::wire::HevcParameterSetCache,
}

impl EncoderState {
    fn new(
        control: &MftEncoderControl,
        device: &windows::Win32::Graphics::Direct3D11::ID3D11Device,
        width: u32,
        height: u32,
    ) -> Result<Self> {
        let encoder = MftEncoder::new(control.current_config(width, height), Some(device))?;
        let generation = 1_u64;
        Ok(Self {
            encoder,
            width,
            height,
            generation,
            param_sets: crate::wire::HevcParameterSetCache::new(generation),
        })
    }

    /// Yeni encoder başarıyla kurulmadan eski state bırakılmaz; kurulunca
    /// generation artar ve vps/sps/pps cache'i aynı atomik adımda invalidate olur.
    fn rebuild(
        &mut self,
        control: &MftEncoderControl,
        device: &windows::Win32::Graphics::Direct3D11::ID3D11Device,
        width: u32,
        height: u32,
    ) -> Result<()> {
        let next = MftEncoder::new(control.current_config(width, height), Some(device))?;
        self.encoder = next;
        self.width = width;
        self.height = height;
        self.generation = self.generation.wrapping_add(1);
        self.param_sets.invalidate_for_generation(self.generation);
        let _ = self.encoder.force_keyframe();
        Ok(())
    }
}

/// Capture thread'i konfigürasyonu.
pub struct CaptureLoopConfig {
    pub output_index: u32,
    pub initial_bitrate: u32,
    pub initial_fps: u16,
    /// istemcinin monitör seçimi buraya yazılır — döngü değişimi görünce
    /// duplication'ı ve encoder'ı yeni çıkışta yeniden kurar; geçersiz index
    /// denemesi başarısız olursa mevcut çıkışa geri yazılır
    pub active_output: Arc<AtomicU32>,
}

/// Capture→encode→session besleme döngüsü — ayrı thread'de çalışır.
/// DXGI frame acquire timeout'lı olduğundan stop bayrağı düzenli kontrol edilir.
/// P4-22: tek pipeline tüm oturumlara yayın yapar — kayıt listesi zayıf referanslı;
/// oturum kapanınca listeden düşer, liste boşalınca döngü biter (Ok döner).
fn hostlog(msg: &str) {
    if let Ok(dir) = std::env::var("LOCALAPPDATA") {
        use std::io::Write;
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(format!("{dir}\\riflo-ui.log"))
        {
            let _ = writeln!(f, "{msg}");
        }
    }
}

pub fn run_capture_loop(
    sessions: Arc<std::sync::Mutex<Vec<std::sync::Weak<HostSession>>>>,
    control: Arc<MftEncoderControl>,
    config: CaptureLoopConfig,
    stop: Arc<AtomicBool>,
) -> Result<()> {
    let mut output_index = config.output_index;
    let mut capture = DxgiCapture::new(output_index)?;
    let (mut width, mut height) = capture.dimensions();
    hostlog(&format!("host: capture kuruldu {}x{}", width, height));
    let mut encoder_state = EncoderState::new(&control, capture.device(), width, height)?;
    let mut converter =
        crate::Nv12Converter::new(capture.device(), capture.context(), width, height)?;
    hostlog("host: encoder kuruldu");

    // runtime fps tek gerçek kaynak olarak control atomiğinden okunur — config yalnızca
    // başlangıç değerini taşır; encoder media type'ı ile timestamp/pacing buradan türetilir
    let mut active_fps = u32::from(control.fps.load(Ordering::Relaxed)).max(1);
    let mut timing = crate::timing::frame_timing(active_fps);
    let mut frame_duration = timing.frame_duration_hns;
    let mut nanos_per_frame = timing.frame_interval_ns;
    let mut next_encode_at: Option<std::time::Instant> = None;
    let mut timestamp: i64 = 0;
    let mut sequence_timestamp: u64 = 0;

    let mut applied_bitrate = control.bitrate.load(Ordering::Relaxed);
    let mut last_session_count = 0usize;
    // dinamik cozunurluk: ABR bitrate dusukken capture output'u kuculur — NV12
    // converter'in D3D11 scaler'i ucretsiz uygular, encoder yeni boyutta restart edilir.
    // macOS host ile ayni esikler: <2.5Mbps 3sn -> %66 -> %50; >6Mbps 20sn -> geri.
    // RIFLO_FORCE_SCALE=66|50 test hook'u: LAN'da ABR dusmedigi icin e2e dogrulamada
    // scale'i zorlar (harness client frame boyut degisimini gozler).
    let scale_steps: [u32; 3] = [100, 66, 50];
    let forced_scale = std::env::var("RIFLO_FORCE_SCALE")
        .ok()
        .and_then(|v| v.parse::<u32>().ok())
        .filter(|v| scale_steps.contains(v));
    let mut scale_idx = forced_scale
        .and_then(|v| scale_steps.iter().position(|x| *x == v))
        .unwrap_or(0);
    let mut applied_scale = 100u32;
    let mut low_bitrate_since: Option<std::time::Instant> = None;
    let mut high_bitrate_since: Option<std::time::Instant> = None;

    while !stop.load(Ordering::Relaxed) {
        // oturum yoksa yakalama yapma — DXGI acquire/encode GPU ve CPU yakmasın;
        // thread process ömrünce yaşar, kayıt dolunca yayın kendiliğinden başlar
        let has_viewers = sessions
            .lock()
            .map(|g| g.iter().any(|w| w.strong_count() > 0))
            .unwrap_or(false);
        if !has_viewers {
            std::thread::sleep(std::time::Duration::from_millis(200));
            continue;
        }
        // monitör seçimi: istemci başka çıkış istediyse duplication + encoder
        // yeni monitörde kurulur — çözünürlük değişimi decoder'a yeni parametre
        // setleriyle taşınır (keyframe zorlanır)
        let wanted = config.active_output.load(Ordering::Relaxed);
        if wanted != output_index {
            match DxgiCapture::new(wanted) {
                Ok(new_capture) => {
                    capture = new_capture;
                    output_index = wanted;
                    let dims = capture.dimensions();
                    width = dims.0;
                    height = dims.1;
                    encoder_state.rebuild(&control, capture.device(), width, height)?;
                    converter = crate::Nv12Converter::new(
                        capture.device(),
                        capture.context(),
                        width,
                        height,
                    )?;
                    // yeni converter/encoder native boyuttadır — applied_scale gerçeği
                    // yansıtmazsa dinamik ölçek kararı değişiklik sanıp yeniden uygulanamazdı
                    applied_scale = 100;
                    next_encode_at = None;
                }
                Err(_) => {
                    // geçersiz index (monitör yok/takılı değil) — istemciye mevcut
                    // çıkış geri yansıtılır, bir daha denenmez
                    config.active_output.store(output_index, Ordering::Relaxed);
                }
            }
        }

        // fps runtime kontrolü: MF_MT_FRAME_RATE media type sabitidir; ICodecAPI
        // ile canlı değişmez. Hedef değiştiyse encoder aynı çözünürlükte yeniden
        // kurulur, timestamp/pacing aynı kararla güncellenir ve stream keyframe'le açılır.
        let target_fps = u32::from(control.fps.load(Ordering::Relaxed)).max(1);
        if target_fps != active_fps {
            encoder_state.rebuild(
                &control,
                capture.device(),
                encoder_state.width,
                encoder_state.height,
            )?;
            active_fps = target_fps;
            timing = crate::timing::frame_timing(active_fps);
            frame_duration = timing.frame_duration_hns;
            nanos_per_frame = timing.frame_interval_ns;
            next_encode_at = None;
            hostlog(&format!("host: fps {active_fps} — encoder yeniden kuruldu"));
        }

        // fps pacing: DXGI değişim-driven'dır; düşük hedef fps'te her dirty frame'i
        // encode etmek ABR kararını etkisiz bırakır. Deadline'a kadar uyumak son
        // görüntüyü biriktirir ama encoder/network yükünü hedefe indirir.
        if let Some(deadline) = next_encode_at {
            let now = std::time::Instant::now();
            if now < deadline {
                std::thread::sleep(deadline.duration_since(now));
            }
        }

        let frame = match capture.acquire_frame(timing.acquire_timeout_ms) {
            Ok(frame) => frame,
            Err(HostError::AcquireTimeout) => continue,
            Err(err) => return Err(err),
        };
        // ABR/kalite profili bitrate değiştirdiyse çalışma zamanında uygula —
        // encoder yeniden kurulumu (akışta kopma) yalnızca vendor runtime set'i
        // desteklemiyorsa devreye girer. Rebuild mevcut encoder boyutunu kullanır;
        // native width/height kullanmak scaled pipeline'ı sessizce bozuyordu.
        let target_bitrate = control.bitrate.load(Ordering::Relaxed);
        if target_bitrate != applied_bitrate {
            if encoder_state.encoder.set_bitrate(target_bitrate) {
                applied_bitrate = target_bitrate;
            } else {
                encoder_state.rebuild(
                    &control,
                    capture.device(),
                    encoder_state.width,
                    encoder_state.height,
                )?;
                applied_bitrate = target_bitrate;
            }
        }
        // dinamik cozunurluk karari — forced modda ABR bypass, yoksa hysteresis'li esikler
        if let Some(forced) = forced_scale {
            if let Some(index) = scale_steps.iter().position(|x| *x == forced) {
                scale_idx = index;
            }
        } else {
            let now = std::time::Instant::now();
            if target_bitrate < 2_500_000 {
                high_bitrate_since = None;
                let since = low_bitrate_since.get_or_insert(now);
                if now.duration_since(*since).as_secs() >= 3 && scale_idx + 1 < scale_steps.len() {
                    scale_idx += 1;
                    low_bitrate_since = Some(now);
                }
            } else if target_bitrate > 6_000_000 {
                low_bitrate_since = None;
                if scale_idx > 0 {
                    let since = high_bitrate_since.get_or_insert(now);
                    if now.duration_since(*since).as_secs() >= 20 {
                        scale_idx -= 1;
                        high_bitrate_since = Some(now);
                    }
                }
            } else {
                low_bitrate_since = None;
                high_bitrate_since = None;
            }
        }
        let wanted_scale = scale_steps.get(scale_idx).copied().unwrap_or(100);
        if wanted_scale != applied_scale {
            let sw = ((u64::from(width) * u64::from(wanted_scale)) / 100) as u32 & !1;
            let sh = ((u64::from(height) * u64::from(wanted_scale)) / 100) as u32 & !1;
            if sw >= 2 && sh >= 2 {
                let scale_result = crate::Nv12Converter::scaled(
                    capture.device(),
                    capture.context(),
                    width,
                    height,
                    sw,
                    sh,
                )
                .and_then(|new_converter| {
                    encoder_state.rebuild(&control, capture.device(), sw, sh)?;
                    converter = new_converter;
                    Ok(())
                });
                match scale_result {
                    Ok(()) => {
                        applied_scale = wanted_scale;
                        next_encode_at = None;
                        hostlog(&format!("host: scale %{wanted_scale} — {sw}x{sh}"));
                    }
                    Err(err) => {
                        // converter+encoder atomik değişmedi; applied_scale hâlâ eski
                        // gerçek boyutu gösterir. scale_idx'i buna gerçekleştirmezsek
                        // pipeline ölçeği ile karar state'i kalıcı olarak ayrışırdı.
                        if let Some(current) = scale_steps.iter().position(|x| *x == applied_scale)
                        {
                            scale_idx = current;
                        }
                        hostlog(&format!(
                            "host: scale hatasi {err} — mevcut olcekte kaliniyor"
                        ));
                    }
                }
            }
        }
        // keyframe: önce kesintisiz yol (ICodecAPI), yoksa yeniden kurulum
        if control.take_keyframe_pending() && !encoder_state.encoder.force_keyframe() {
            encoder_state.rebuild(
                &control,
                capture.device(),
                encoder_state.width,
                encoder_state.height,
            )?;
        }
        // yayın listesi: ölenleri ayıkla, boşsa pipeline'ı bitir
        let targets: Vec<Arc<HostSession>> = {
            let Ok(mut guard) = sessions.lock() else {
                continue;
            };
            guard.retain(|weak| weak.strong_count() > 0);
            // yeni katılan varsa keyframe zorla — akışın ortasına düşen decode edemez
            if guard.len() != last_session_count {
                let _ = encoder_state.encoder.force_keyframe();
                last_session_count = guard.len();
            }
            guard.iter().filter_map(std::sync::Weak::upgrade).collect()
        };
        if targets.is_empty() {
            capture.release_frame()?;
            continue;
        }
        let encode_started = std::time::Instant::now();
        let nv12 = converter.convert(&frame.texture)?;
        let outputs = encoder_state
            .encoder
            .encode_frame(nv12, timestamp, frame_duration)?;
        // deadline sabit takvimde ilerler — acquire bekleme + uyku overshoot'u her
        // kareye eklenirse efektif hız hedefin altına kilitlenir (60fps hedefinde
        // wire'da ~30fps ölçülmüştü); takvim çapası bu ekstrayı jitter'a indirger
        next_encode_at = Some(crate::timing::next_frame_deadline(
            next_encode_at,
            encode_started,
            nanos_per_frame,
        ));
        {
            use std::sync::atomic::AtomicU64;
            static SENT: AtomicU64 = AtomicU64::new(0);
            let n = SENT.fetch_add(1, Ordering::Relaxed);
            if n < 4 || n % 120 == 0 {
                hostlog(&format!(
                    "host: encode+send frame {} targets={} outputs={}",
                    n,
                    targets.len(),
                    outputs.len()
                ));
            }
        }
        for output in outputs {
            // MFT encoder annexb uretir ama wire formati length-prefixed (avcc).
            // Ham output'a fallback YOK: normalize edilemeyen access unit düşer;
            // apple/webcodecs tarafında decode başlatılamayan annexb asla wire'a çıkmaz.
            let data = match crate::wire::hevc_encoder_output_to_wire(&output.data) {
                Ok(data) => data,
                Err(err) => {
                    static WIRE_ERR_LOGGED: AtomicU32 = AtomicU32::new(0);
                    if WIRE_ERR_LOGGED.fetch_add(1, Ordering::Relaxed) < 6 {
                        hostlog(&format!(
                            "host: encoder wire format hatasi, kare dusuruldu: {err}"
                        ));
                    }
                    continue;
                }
            };
            // keyframe bayrağı bitstream'den okunur — zorlanan IDR'ler de doğru işaretlenir;
            // sonradan katılan client yalnızca bu bayrakla parametre setlerini kurar
            let keyframe = sequence_timestamp == 0 || crate::wire::is_hevc_keyframe(&data);
            if keyframe {
                let _ = encoder_state.param_sets.observe_access_unit(&data);
            }
            // vps/sps/pps keyframe'de yoksa bu encoder generation'ına ait cache'ten
            // prepend edilir (MFT ilk IDR'ye gomer, sonraki GOP keyframe'lerinde gommeyebilir)
            let data = if keyframe && !crate::wire::has_hevc_param_sets(&data) {
                if let Some(sets) = encoder_state.param_sets.cached() {
                    let mut out = Vec::with_capacity(sets.len() + data.len());
                    out.extend_from_slice(sets);
                    out.extend_from_slice(&data);
                    out
                } else {
                    data
                }
            } else {
                data
            };
            for target in &targets {
                let _ = target.send_video_frame(
                    &data,
                    sequence_timestamp,
                    riflo_protocol::Codec::Hevc,
                    0,
                    keyframe,
                );
            }
        }
        capture.release_frame()?;
        timestamp += frame_duration;
        sequence_timestamp = sequence_timestamp.wrapping_add(nanos_per_frame);
    }
    Ok(())
}

/// Host pano senkron döngüsü — tokio task'i olarak çalışır, yerel değişimi poll edip
/// peer'a gönderir. 500ms aralık macOS ClipboardSync ile aynı.
/// ClipboardSync Send olmadığından task tek thread'de tutulmalı (spawn_local veya
/// doğrudan await ile sürülmeli).
pub async fn run_clipboard_loop(session: Arc<HostSession>, stop: Arc<AtomicBool>) {
    let enabled = Arc::new(AtomicBool::new(true));
    run_clipboard_loop_gated(session, stop, enabled).await;
}

/// `run_clipboard_loop`'un kullanıcı ayarıyla kapılanan varyantı. Kapalıyken
/// yerel pano wire'a çıkmaz; yeniden açılınca sequence-number farkı nedeniyle
/// güncel içerik bir kez gönderilir (kullanıcının beklediği doğal toparlanma).
pub async fn run_clipboard_loop_gated(
    session: Arc<HostSession>,
    stop: Arc<AtomicBool>,
    enabled: Arc<AtomicBool>,
) {
    let mut sync = ClipboardSync::new();
    while !stop.load(Ordering::Relaxed) {
        if enabled.load(Ordering::Relaxed)
            && let Some(content) = sync.poll_local_change()
        {
            use crate::clipboard::ClipboardContent;
            let message = match content {
                ClipboardContent::Text(text) => riflo_protocol::ClipboardMessage::Text(text),
                ClipboardContent::Png(png) => riflo_protocol::ClipboardMessage::ImagePng(png),
            };
            // gönderim hatası döngüyü öldürmemeli — pano best-effort senkron
            let _ = session.send_clipboard(&message).await;
        }
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    }
}

/// Uzak pano metnini sisteme uygulayan callback adaptörü.
/// HostSession constructor'ının istediği `FnMut(ClipboardMessage) + Send` imzasına uyar.
pub fn clipboard_apply_callback() -> impl FnMut(riflo_protocol::ClipboardMessage) + Send {
    clipboard_apply_callback_gated(Arc::new(AtomicBool::new(true)))
}

/// Uzak panoyu uygulama callback'inin kullanıcı ayarıyla kapılanan varyantı.
/// Kapalıyken mesaj düşer; host panosu uzak client tarafından değiştirilemez.
pub fn clipboard_apply_callback_gated(
    enabled: Arc<AtomicBool>,
) -> impl FnMut(riflo_protocol::ClipboardMessage) + Send {
    let mut sync = ClipboardSync::new();
    move |message| {
        if !enabled.load(Ordering::Relaxed) {
            return;
        }
        use crate::clipboard::ClipboardContent;
        let content = match message {
            riflo_protocol::ClipboardMessage::Text(text) => ClipboardContent::Text(text),
            riflo_protocol::ClipboardMessage::ImagePng(png) => ClipboardContent::Png(png),
        };
        // e2e observability: remote pano uygulama kaniti — metin truncate edilir
        if let ClipboardContent::Text(t) = &content {
            static CLIP_LOGGED: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
            if CLIP_LOGGED.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 4 {
                // wire'dan gelen UTF-8'in 32. baytı char boundary olmayabilir —
                // byte slicing panic=abort altında tüm host process'i öldürürdü
                let preview: String = t.chars().take(32).collect();
                crate::diag::dlog(&format!(
                    "host: remote pano text len={} ilk={preview:?}",
                    t.len()
                ));
            }
        }
        let _ = sync.apply_remote(&content);
    }
}

//! Windows host oturum orkestrasyonu — capture→encode→net ve input injection zinciri.
//! DXGI/MFT çağrıları thread-affine olduğundan özel capture thread'i kullanılır;
//! `send_video_frame` senkron olduğu için oturuma doğrudan beslenir.

use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU16, Ordering};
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
        let Ok(injector) = self.injector.lock() else { return };
        let result = match message {
            InputMessage::Key { usage_id, action } => {
                injector.inject_key(usage_id, matches!(action, riflo_protocol::KeyAction::Down))
            }
            InputMessage::MouseMove { mode, x, y } => match mode {
                riflo_protocol::MouseMoveMode::Absolute => injector.inject_mouse_move_absolute(x, y),
                riflo_protocol::MouseMoveMode::Relative => injector.inject_mouse_move_relative(x, y),
            },
            InputMessage::MouseButton { button, action } => {
                let index = match button {
                    riflo_protocol::MouseButton::Left => 0,
                    riflo_protocol::MouseButton::Right => 1,
                    riflo_protocol::MouseButton::Middle => 2,
                    riflo_protocol::MouseButton::X1 => 3,
                    riflo_protocol::MouseButton::X2 => 4,
                };
                injector.inject_mouse_button(index, matches!(action, riflo_protocol::KeyAction::Down))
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


/// length-prefixed akista vps(32)+sps(33)+pps(34) ucü de var mi
fn has_hevc_param_sets(data: &[u8]) -> bool {
    let mut mask = 0_u8;
    let mut off = 0_usize;
    while off + 5 <= data.len() {
        let len = u32::from_be_bytes([data[off], data[off+1], data[off+2], data[off+3]]) as usize;
        if len == 0 || len > 1_000_000 || off + 4 + len > data.len() { break; }
        match (data[off + 4] >> 1) & 0x3f {
            32 => mask |= 1,
            33 => mask |= 2,
            34 => mask |= 4,
            _ => {}
        }
        if mask == 7 { return true; }
        off += 4 + len;
    }
    false
}

/// ilk keyframe'deki vps/sps/pps'i length-prefixed olarak cache'ler;
/// read=true ise mevcut cache'i dondurur (yazmaz)
fn param_sets_cache(data: &[u8], read: bool) -> Option<Vec<u8>> {
    use std::sync::Mutex;
    static CACHE: Mutex<Option<Vec<u8>>> = Mutex::new(None);
    let mut guard = CACHE.lock().ok()?;
    if read {
        return guard.clone();
    }
    if guard.is_some() {
        return guard.clone();
    }
    // data'dan vps/sps/pps nallerini length-prefixed olarak topla
    let mut out = Vec::new();
    let mut found = 0_u8;
    let mut off = 0_usize;
    while off + 5 <= data.len() {
        let len = u32::from_be_bytes([data[off], data[off+1], data[off+2], data[off+3]]) as usize;
        if len == 0 || len > 1_000_000 || off + 4 + len > data.len() { break; }
        let nt = (data[off + 4] >> 1) & 0x3f;
        if (32..=34).contains(&nt) {
            out.extend_from_slice(&data[off..off + 4 + len]);
            found |= 1 << (nt - 32);
        }
        off += 4 + len;
    }
    if found == 7 {
        *guard = Some(out.clone());
        Some(out)
    } else {
        None
    }
}

/// HEVC length-prefixed akışta IDR keyframe var mı — encoder MFT çıktısını inceler.
/// Wire keyframe bayrağı bitstream gerçeğinden gelmelidir: force_keyframe ile üretilen
/// IDR'ler kontrol bayrağına değil stream'e yazılır ve bayrak yarışı (take→load) gerçeği kaçırır.
fn is_hevc_keyframe(data: &[u8]) -> bool {
    let mut offset = 0usize;
    // ilk birkaç NAL yeterli: VPS/SPS/PPS sonrası ilk VCL gelir
    for _ in 0..8 {
        if offset + 5 > data.len() {
            return false;
        }
        let len = u32::from_be_bytes(data[offset..offset + 4].try_into().unwrap_or([0; 4])) as usize;
        if len == 0 || offset + 4 + len > data.len() {
            return false;
        }
        let nal_type = (data[offset + 4] >> 1) & 0x3f;
        // 19=IDR_W_RADL, 20=IDR_N_LP — VCL keyframe; 0-31 arası VCL'dir
        if nal_type < 32 {
            return nal_type == 19 || nal_type == 20;
        }
        offset += 4 + len;
    }
    false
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
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(format!("{dir}\\riflo-ui.log")) {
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
    let mut encoder = MftEncoder::new(control.current_config(width, height), Some(capture.device()))?;
    let mut converter = crate::Nv12Converter::new(capture.device(), capture.context(), width, height)?;
    hostlog("host: encoder kuruldu");
    let frame_duration = MftEncoder::frame_duration_hns(config.initial_fps.into());
    let mut timestamp: i64 = 0;
    let mut sequence_timestamp: u64 = 0;
    let nanos_per_frame = 1_000_000_000_u64 / u64::from(config.initial_fps.max(1));

    let mut applied_bitrate = config.initial_bitrate;
    let mut last_session_count = 0usize;
    // dinamik cozunurluk: ABR bitrate dusukken capture output'u kuculur — NV12
    // converter'in D3D11 scaler'i ucretsiz uygular, encoder yeni boyutta restart edilir.
    // macOS host ile ayni esikler: <2.5Mbps 3sn -> %66 -> %50; >6Mbps 20sn -> geri.
    // RIFLO_FORCE_SCALE=66|50 test hook'u: LAN'da ABR dusmedigi icin e2e dogrulamada
    // scale'i zorlar (harness client frame boyut degisimini gozler).
    let scale_steps: [u32; 3] = [100, 66, 50];
    let forced_scale = std::env::var("RIFLO_FORCE_SCALE").ok()
        .and_then(|v| v.parse::<u32>().ok())
        .filter(|v| scale_steps.contains(v));
    let mut scale_idx = forced_scale.map(|v| scale_steps.iter().position(|x| *x == v).unwrap()).unwrap_or(0);
    let mut applied_scale = 100u32;
    let mut low_bitrate_since: Option<std::time::Instant> = None;
    let mut high_bitrate_since: Option<std::time::Instant> = None;

    while !stop.load(Ordering::Relaxed) {
        // oturum yoksa yakalama yapma — DXGI acquire/encode GPU ve CPU yakmasın;
        // thread process ömrünce yaşar, kayıt dolunca yayın kendiliğinden başlar
        let has_viewers = sessions.lock().map(|g| g.iter().any(|w| w.strong_count() > 0)).unwrap_or(false);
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
                    encoder = MftEncoder::new(control.current_config(width, height), Some(capture.device()))?;
                    converter = crate::Nv12Converter::new(capture.device(), capture.context(), width, height)?;
                    let _ = encoder.force_keyframe();
                }
                Err(_) => {
                    // geçersiz index (monitör yok/takılı değil) — istemciye mevcut
                    // çıkış geri yansıtılır, bir daha denenmez
                    config.active_output.store(output_index, Ordering::Relaxed);
                }
            }
        }
        let frame = match capture.acquire_frame(33) {
            Ok(frame) => frame,
            Err(HostError::AcquireTimeout) => continue,
            Err(err) => return Err(err),
        };
        // ABR/kalite profili bitrate değiştirdiyse çalışma zamanında uygula —
        // encoder yeniden kurulumu (akışta kopma) yalnızca vendor runtime set'i
        // desteklemiyorsa devreye girer
        let target_bitrate = control.bitrate.load(Ordering::Relaxed);
        if target_bitrate != applied_bitrate {
            if encoder.set_bitrate(target_bitrate) {
                applied_bitrate = target_bitrate;
            } else {
                encoder = MftEncoder::new(control.current_config(width, height), Some(capture.device()))?;
                applied_bitrate = target_bitrate;
            }
        }
        // dinamik cozunurluk karari — forced modda ABR bypass, yoksa hysteresis'li esikler
        if let Some(forced) = forced_scale {
            scale_idx = scale_steps.iter().position(|x| *x == forced).unwrap();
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
        let wanted_scale = scale_steps[scale_idx];
        if wanted_scale != applied_scale {
            let sw = ((u64::from(width) * u64::from(wanted_scale)) / 100) as u32 & !1;
            let sh = ((u64::from(height) * u64::from(wanted_scale)) / 100) as u32 & !1;
            if sw >= 2 && sh >= 2 {
                match crate::Nv12Converter::scaled(capture.device(), capture.context(), width, height, sw, sh)
                    .and_then(|conv| {
                        encoder = MftEncoder::new(control.current_config(sw, sh), Some(capture.device()))?;
                        converter = conv;
                        Ok(())
                    }) {
                    Ok(()) => {
                        applied_scale = wanted_scale;
                        let _ = encoder.force_keyframe();
                        hostlog(&format!("host: scale %{wanted_scale} — {sw}x{sh}"));
                    }
                    Err(err) => {
                        hostlog(&format!("host: scale hatasi {err} — tam boyutta kaliniyor"));
                        scale_idx = 0;
                        applied_scale = 100;
                    }
                }
            }
        }
        // keyframe: önce kesintisiz yol (ICodecAPI), yoksa yeniden kurulum
        if control.take_keyframe_pending() && !encoder.force_keyframe() {
            encoder = MftEncoder::new(control.current_config(width, height), Some(capture.device()))?;
        }
        // yayın listesi: ölenleri ayıkla, boşsa pipeline'ı bitir
        let targets: Vec<Arc<HostSession>> = {
            let Ok(mut guard) = sessions.lock() else { continue };
            guard.retain(|weak| weak.strong_count() > 0);
            // yeni katılan varsa keyframe zorla — akışın ortasına düşen decode edemez
            if guard.len() != last_session_count {
                let _ = encoder.force_keyframe();
                last_session_count = guard.len();
            }
            guard.iter().filter_map(std::sync::Weak::upgrade).collect()
        };
        if targets.is_empty() {
            capture.release_frame()?;
            continue;
        }
        let nv12 = converter.convert(&frame.texture)?;
        let outputs = encoder.encode_frame(nv12, timestamp, frame_duration)?;
        {
            use std::sync::atomic::AtomicU64;
            static SENT: AtomicU64 = AtomicU64::new(0);
            let n = SENT.fetch_add(1, Ordering::Relaxed);
            if n < 4 || n % 120 == 0 {
                hostlog(&format!("host: encode+send frame {} targets={} outputs={}", n, targets.len(), outputs.len()));
            }
        }
        for output in outputs {
            // MFT encoder annexb uretir ama wire formati length-prefixed (avcc) —
            // apple extractParameterSets ve webcodecs bunu bekler. annexb gonderildigi
            // icin macOS/ios client hic decode baslatamiyordu (hex kanitli:
            // 00 00 00 01 start-code'lari wire'da length olarak parse ediliyordu)
            let data = crate::wire::annexb_to_length_prefixed(&output.data);
            let data = if data.is_empty() { output.data } else { data };
            // keyframe bayrağı bitstream'den okunur — zorlanan IDR'ler de doğru işaretlenir;
            // sonradan katılan client yalnızca bu bayrakla parametre setlerini kurar
            let keyframe = sequence_timestamp == 0 || is_hevc_keyframe(&data);
            // vps/sps/pps keyframe'de yoksa ilk keyframe'den cache'lenen setleri prepend et
            // (MFT ilk IDR'ye gomer, sonraki GOP keyframe'lerinde gommeyebilir)
            let data = if keyframe && !has_hevc_param_sets(&data) {
                if let Some(sets) = param_sets_cache(&data, true) {
                    let mut out = sets;
                    out.extend_from_slice(&data);
                    out
                } else {
                    data
                }
            } else {
                if keyframe {
                    let _ = param_sets_cache(&data, false);
                }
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
    let mut sync = ClipboardSync::new();
    while !stop.load(Ordering::Relaxed) {
        if let Some(content) = sync.poll_local_change() {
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
    let mut sync = ClipboardSync::new();
    move |message| {
        use crate::clipboard::ClipboardContent;
        let content = match message {
            riflo_protocol::ClipboardMessage::Text(text) => ClipboardContent::Text(text),
            riflo_protocol::ClipboardMessage::ImagePng(png) => ClipboardContent::Png(png),
        };
        // e2e observability: remote pano uygulama kaniti — metin truncate edilir
        if let ClipboardContent::Text(t) = &content {
            static CLIP_LOGGED: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
            if CLIP_LOGGED.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 4 {
                crate::diag::dlog(&format!("host: remote pano text len={} ilk={:?}", t.len(), &t[..t.len().min(32)]));
            }
        }
        let _ = sync.apply_remote(&content);
    }
}

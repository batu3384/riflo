//! Flutter host tarafının platform medya köprüsü.
//!
//! Windows'ta DXGI/MFT pipeline'ı `riflo-host-win` primitifleriyle kurulur;
//! diğer platformlarda mevcut transport-only davranış korunur. Bu ayrım
//! macOS geliştirme döngüsünün Windows API'lerinden bağımsız derlenmesini sağlar.

use std::sync::Arc;

/// ABR bunları telemetriyle aşağı çekebilir; her yeni oturum bu baseline'dan başlar.
/// Değerler crates/riflo-winapp/src/host.rs ile bilinçli olarak aynıdır.
#[cfg(any(test, target_os = "windows"))]
pub(super) const INITIAL_BITRATE: u32 = 8_000_000;
#[cfg(any(test, target_os = "windows"))]
pub(super) const INITIAL_FPS: u16 = 60;

/// HostSession constructor'ının ihtiyaç duyduğu kontrol/callback demeti.
pub(super) struct HostSessionHooks {
    pub(super) encoder: Arc<dyn riflo_net::EncoderControl>,
    pub(super) input: riflo_net::InputCallback,
    pub(super) clipboard: riflo_net::ClipboardCallback,
    pub(super) monitor: Box<dyn FnMut(u8) + Send>,
}

/// Client'in control-stream handler'ını bağlamasına zaman tanımak için monitor
/// listesi birkaç kez gönderilir. Legacy Windows host ile aynı takvim: ilk deneme
/// connect sonrası race'i kapatır, sonraki iki deneme yavaş UI kurulumunu yakalar.
#[cfg(any(test, target_os = "windows"))]
fn monitor_retry_delay_ms(attempt: u32) -> u64 {
    400 + u64::from(attempt) * 800
}

#[cfg(not(target_os = "windows"))]
mod platform {
    use super::HostSessionHooks;
    use std::sync::atomic::AtomicBool;
    use std::sync::Arc;

    /// Windows medya motoru olmayan platformlarda transport-only fallback.
    /// Bu davranış mevcut Flutter host'unun değişmemiş macOS/Linux yoludur.
    /// `pub` yalnızca private platform modülünden kontrollü re-export içindir.
    /// Boş süslü-parantez gövdesi bilinçli: FRB codegen parser'i unit struct'ta
    /// panikliyor (2.11.1) — braces formu parser'i atlatır, semantik aynıdır.
    pub struct HostMediaState {}

    impl HostMediaState {
        pub const fn new() -> Self {
            Self {}
        }

        pub const fn ensure_started(&self) {}

        pub const fn sync_presence(
            &self,
            _active_sessions: usize,
            _privacy_shield: bool,
            _keep_awake: bool,
        ) {
        }

        pub const fn set_clipboard_sync(&self, _enabled: bool) {}

        pub fn session_hooks(&self) -> HostSessionHooks {
            HostSessionHooks {
                encoder: Arc::new(riflo_net::NoopEncoderControl),
                input: Box::new(|_| {}),
                clipboard: Box::new(|_| {}),
                monitor: Box::new(|_| {}),
            }
        }

        pub fn register_session(&self, _session: &Arc<riflo_net::HostSession>) -> Arc<AtomicBool> {
            Arc::new(AtomicBool::new(false))
        }
    }
}

#[cfg(target_os = "windows")]
mod platform {
    use super::{monitor_retry_delay_ms, HostSessionHooks, INITIAL_BITRATE, INITIAL_FPS};
    use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
    use std::sync::{Arc, Mutex as StdMutex, Weak};

    use riflo_net::EncoderControl;

    const MONITOR_LIST_ATTEMPTS: u32 = 3;
    const PIPELINE_RESTART_DELAY: std::time::Duration = std::time::Duration::from_secs(2);

    /// Paylaşılan Windows medya motoru durumu. Tek DXGI capture + tek MFT encoder
    /// tüm inbound oturumlara fan-out yapar; oturumlar zayıf kayıtla tutulur.
    pub struct HostMediaState {
        media_sessions: Arc<StdMutex<Vec<Weak<riflo_net::HostSession>>>>,
        encoder_control: Arc<riflo_host_win::MftEncoderControl>,
        active_output: Arc<AtomicU32>,
        pipeline_started: AtomicBool,
        pipeline_stop: Arc<AtomicBool>,
        clipboard_sync: Arc<AtomicBool>,
        shield_active: AtomicBool,
    }

    impl HostMediaState {
        pub fn new() -> Self {
            Self {
                media_sessions: Arc::new(StdMutex::new(Vec::new())),
                encoder_control: Arc::new(riflo_host_win::MftEncoderControl::new(
                    INITIAL_BITRATE,
                    INITIAL_FPS,
                )),
                active_output: Arc::new(AtomicU32::new(0)),
                pipeline_started: AtomicBool::new(false),
                pipeline_stop: Arc::new(AtomicBool::new(false)),
                clipboard_sync: Arc::new(AtomicBool::new(true)),
                shield_active: AtomicBool::new(false),
            }
        }

        /// Capture ve sistem-sesi fan-out thread'lerini ilk sharing açılışında başlatır.
        /// Pipeline legacy winapp'teki gibi process ömrünce yaşar: sharing kapanınca
        /// oturum kalmadığı için acquire/encode yapılmaz; yeniden açılış aynı motoru kullanır.
        pub fn ensure_started(&self) {
            if self.pipeline_started.swap(true, Ordering::AcqRel) {
                return;
            }
            self.spawn_capture_supervisor();
            self.spawn_audio_fanout();
        }

        /// Kullanıcı pano paylaşımı tercihi. Yeni ve mevcut oturumların callback'leri
        /// aynı atomic'i okuduğu için değişiklik anında iki yönde de geçerlidir.
        pub fn set_clipboard_sync(&self, enabled: bool) {
            self.clipboard_sync.store(enabled, Ordering::Relaxed);
        }

        /// Aktif istemci sayısına bağlı yerel davranışlar: gizlilik katmanı ve
        /// ekran-uyanık kalma. Hata burada loglanır; bu yardımcılar oturumun ana
        /// medya yolunu asla fail etmemelidir.
        pub fn sync_presence(
            &self,
            active_sessions: usize,
            privacy_shield: bool,
            keep_awake: bool,
        ) {
            let shield_active = privacy_shield && active_sessions > 0;
            if self.shield_active.swap(shield_active, Ordering::Relaxed) != shield_active {
                let result = if shield_active {
                    riflo_host_win::privacy_shield_show()
                } else {
                    riflo_host_win::privacy_shield_hide()
                };
                if let Err(err) = result {
                    super::super::dbglog(&format!("host-media: privacy shield hatasi: {err}"));
                }
            }

            riflo_host_win::set_session_keep_awake(keep_awake && active_sessions > 0);
        }

        /// HostSession için gerçek encoder/input/clipboard/monitor callback'leri.
        /// Baseline reset cross-session poisoning fix'inin aynısıdır: control atomikleri
        /// process-global, ABR kararları oturum-bazlı olduğundan eski oturumun düşük
        /// hedefi yeni sağlıklı oturuma taşmamalıdır.
        pub fn session_hooks(&self) -> HostSessionHooks {
            self.encoder_control.set_target_fps(INITIAL_FPS);
            self.encoder_control.set_target_bitrate(INITIAL_BITRATE);

            let injection = Arc::new(riflo_host_win::InjectionBridge::new());
            let input_callback = {
                let injection = Arc::clone(&injection);
                Box::new(move |message: riflo_protocol::InputMessage| {
                    static INPUT_LOGGED: std::sync::atomic::AtomicU32 =
                        std::sync::atomic::AtomicU32::new(0);
                    let n = INPUT_LOGGED.fetch_add(1, Ordering::Relaxed);
                    if n < 6 {
                        super::super::dbglog(&format!(
                            "host-media: input #{n} {:?}",
                            std::mem::discriminant(&message)
                        ));
                    }
                    injection.handle(message);
                }) as riflo_net::InputCallback
            };
            let output = Arc::clone(&self.active_output);
            let monitor_callback = Box::new(move |monitor: u8| {
                output.store(u32::from(monitor), Ordering::Relaxed);
            }) as Box<dyn FnMut(u8) + Send>;

            let encoder: Arc<dyn EncoderControl> = self.encoder_control.clone();
            HostSessionHooks {
                encoder,
                input: input_callback,
                clipboard: Box::new(riflo_host_win::clipboard_apply_callback_gated(Arc::clone(
                    &self.clipboard_sync,
                ))),
                monitor: monitor_callback,
            }
        }

        /// Oturumu paylaşılan medya pipeline'ına kaydeder ve oturum-bazlı yardımcı
        /// akışları başlatır. Dönen bayrak oturum kapanınca set edilir.
        pub fn register_session(&self, session: &Arc<riflo_net::HostSession>) -> Arc<AtomicBool> {
            self.ensure_started();
            let stop = Arc::new(AtomicBool::new(false));
            if let Ok(mut guard) = self.media_sessions.lock() {
                guard.push(Arc::downgrade(session));
                super::super::dbglog(&format!("host-media: media kaydi — {} oturum", guard.len()));
            }

            spawn_monitor_list(Arc::clone(session));
            let cursor_stop = Arc::clone(&stop);
            let cursor_session = Arc::clone(session);
            super::super::spike_runtime().spawn(async move {
                riflo_host_win::run_cursor_loop(cursor_session, cursor_stop).await;
            });
            let clipboard_stop = Arc::clone(&stop);
            let clipboard_session = Arc::clone(session);
            let clipboard_enabled = Arc::clone(&self.clipboard_sync);
            super::super::spike_runtime().spawn(async move {
                riflo_host_win::run_clipboard_loop_gated(
                    clipboard_session,
                    clipboard_stop,
                    clipboard_enabled,
                )
                .await;
            });
            spawn_remote_mic_playback(session, Arc::clone(&stop));
            spawn_file_receiver(session);
            stop
        }

        fn spawn_capture_supervisor(&self) {
            let media_sessions = Arc::clone(&self.media_sessions);
            let control = Arc::clone(&self.encoder_control);
            let active_output = Arc::clone(&self.active_output);
            let stop = Arc::clone(&self.pipeline_stop);
            spawn_named_thread("riflo-flutter-host-video", move || {
                // DXGI/MFT kurulumu geçici olarak başarısız olabilir (GPU yeniden
                // yapılanması, oturum geçişi). Legacy host ile aynı supervisor:
                // ilk geçici hata video pipeline'ını kalıcı öldürmemeli.
                while !stop.load(Ordering::Relaxed) {
                    let config = riflo_host_win::CaptureLoopConfig {
                        output_index: 0,
                        initial_bitrate: INITIAL_BITRATE,
                        initial_fps: INITIAL_FPS,
                        active_output: Arc::clone(&active_output),
                    };
                    let result = riflo_host_win::run_capture_loop(
                        Arc::clone(&media_sessions),
                        Arc::clone(&control),
                        config,
                        Arc::clone(&stop),
                    );
                    if stop.load(Ordering::Relaxed) {
                        break;
                    }
                    match result {
                        Ok(()) => super::super::dbglog(
                            "host-media: capture dongusu beklenmedik sekilde bitti; yeniden kuruluyor",
                        ),
                        Err(err) => super::super::dbglog(&format!(
                            "host-media: capture dongusu bitti, yeniden: {err}"
                        )),
                    }
                    std::thread::sleep(PIPELINE_RESTART_DELAY);
                }
            });
        }

        fn spawn_audio_fanout(&self) {
            let media_sessions = Arc::clone(&self.media_sessions);
            let stop = Arc::clone(&self.pipeline_stop);
            spawn_named_thread("riflo-flutter-host-audio", move || {
                let capture = match riflo_host_win::WasapiLoopbackCapture::new() {
                    Ok(capture) => capture,
                    Err(err) => {
                        super::super::dbglog(&format!(
                            "host-media: sistem sesi yakalama acilamadi: {err}"
                        ));
                        return;
                    }
                };
                while !stop.load(Ordering::Relaxed) {
                    let targets = live_sessions(&media_sessions);
                    if targets.is_empty() {
                        std::thread::sleep(std::time::Duration::from_millis(200));
                        continue;
                    }
                    match capture.read_pending() {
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
    }

    fn spawn_named_thread(name: &str, work: impl FnOnce() + Send + 'static) {
        if let Err(err) = std::thread::Builder::new()
            .name(name.to_string())
            .spawn(work)
        {
            super::super::dbglog(&format!("host-media: thread baslatilamadi {name}: {err}"));
        }
    }

    fn live_sessions(
        media_sessions: &Arc<StdMutex<Vec<Weak<riflo_net::HostSession>>>>,
    ) -> Vec<Arc<riflo_net::HostSession>> {
        match media_sessions.lock() {
            Ok(mut guard) => {
                guard.retain(|weak| weak.strong_count() > 0);
                guard.iter().filter_map(Weak::upgrade).collect()
            }
            Err(_) => Vec::new(),
        }
    }

    fn spawn_monitor_list(session: Arc<riflo_net::HostSession>) {
        super::super::spike_runtime().spawn(async move {
            // Client'in monitor-list handler'ını bağlamasına zaman tanı. Liste idempotent;
            // connect sonrası race'i kapatmak için legacy host ile aynı üç deneme yapılır.
            let monitors = riflo_host_win::enumerate_outputs();
            super::super::dbglog(&format!(
                "host-media: monitor listesi {} kayit",
                monitors.len()
            ));
            if monitors.is_empty() {
                return;
            }
            for attempt in 0..MONITOR_LIST_ATTEMPTS {
                tokio::time::sleep(std::time::Duration::from_millis(monitor_retry_delay_ms(
                    attempt,
                )))
                .await;
                let sent = session
                    .send_control(riflo_protocol::ControlMessage::MonitorList {
                        monitors: monitors.clone(),
                    })
                    .await;
                super::super::dbglog(&format!(
                    "host-media: monitor listesi gonderim={} deneme={attempt}",
                    sent.is_ok()
                ));
                if sent.is_err() {
                    break;
                }
            }
        });
    }

    /// Client mikrofon datagramlarını jitter playout ile varsayılan çıkışa yazar.
    /// Aynı dispatcher Ping/Pong da yanıtladığı için bu task yalnız mic değil,
    /// host-side ABR telemetrisinin RTT ölçümü için de zorunludur.
    fn spawn_remote_mic_playback(session: &Arc<riflo_net::HostSession>, stop: Arc<AtomicBool>) {
        let conn = session.connection().clone();
        let (video_tx, video_rx) = tokio::sync::mpsc::channel(64);
        let (audio_tx, mut audio_rx) = tokio::sync::mpsc::channel(64);
        // Host'ta inbound video datagramı anlamsız; receiver düşer, dropped sayacı zararsızdır.
        drop(video_rx);
        let dispatcher = Arc::new(riflo_net::DatagramDispatcher::start(
            conn, video_tx, audio_tx,
        ));
        super::super::spike_runtime().spawn(async move {
            // Dispatcher'ı task ömrüne bağla: oturum kapanınca datagram okuyucu da ölür.
            let _dispatcher = dispatcher;
            let Ok(mut player) = riflo_net::AudioPlayer::new(3) else {
                super::super::dbglog("host-media: uzak mic jitter player acilamadi");
                return;
            };
            struct SendRender(riflo_host_win::WasapiRender);
            // WASAPI render client'i COINIT_MULTITHREADED ile kurulur ve yalnızca bu
            // task içinde seri kullanılır; COM nesnesi thread'ler arasında paylaşılmaz.
            unsafe impl Send for SendRender {}
            let mut render = riflo_host_win::WasapiRender::new().ok().map(SendRender);
            if render.is_none() {
                super::super::dbglog("host-media: uzak mic render acilmadi (WASAPI)");
            }
            let started = std::time::Instant::now();
            let mut playout = tokio::time::interval(std::time::Duration::from_millis(20));
            let mut heard = false;
            let mut last_packet = started;
            loop {
                if stop.load(Ordering::Relaxed) {
                    break;
                }
                tokio::select! {
                    datagram = audio_rx.recv() => {
                        let Some(datagram) = datagram else { break };
                        if !heard {
                            super::super::dbglog("host-media: uzak mic akisi basladi");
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
                                static ERR_COUNT: std::sync::atomic::AtomicU32 =
                                    std::sync::atomic::AtomicU32::new(0);
                                if ERR_COUNT.fetch_add(1, Ordering::Relaxed) < 3 {
                                    super::super::dbglog(&format!(
                                        "host-media: uzak mic write hatasi: {err}"
                                    ));
                                }
                            }
                        }
                    }
                }
            }
        });
    }

    /// Uzak dosya gezgini + aktarım: trusted peer listeleyebilir, çekebilir ve
    /// Downloads altına bırakabilir. İsim leaf'e indirgenerek traversal engellenir.
    fn spawn_file_receiver(session: &Arc<riflo_net::HostSession>) {
        let conn = session.connection().clone();
        super::super::spike_runtime().spawn(async move {
            let offer: riflo_net::OfferCallback = Arc::new(|incoming| {
                let dir = std::env::var_os("USERPROFILE")
                    .map(std::path::PathBuf::from)
                    .map(|path| path.join("Downloads"))
                    .unwrap_or_else(|| std::path::PathBuf::from("."));
                let dest = dir.join(riflo_net::sanitize_file_name(&incoming.name));
                super::super::spike_runtime().spawn(async move {
                    incoming.accept(dest).await;
                });
            });
            let progress: riflo_net::RecvProgressCallback = Arc::new(|_, _, _, _| {});
            riflo_net::file_accept_loop(conn, offer, progress).await;
        });
    }
}

pub(super) use platform::HostMediaState;

#[cfg(test)]
mod tests {
    use super::{monitor_retry_delay_ms, HostMediaState, INITIAL_BITRATE, INITIAL_FPS};

    #[test]
    fn monitor_retry_schedule_matches_legacy_race_window() {
        let delays: Vec<u64> = (0..3).map(monitor_retry_delay_ms).collect();
        assert_eq!(delays, vec![400, 1200, 2000]);
    }

    #[test]
    fn hooks_start_from_legacy_media_baseline() {
        // Baseline sabitleri cross-session poisoning fix'inin sözleşmesidir; yanlışlıkla
        // düşük ABR değerine çekilirse yeni oturumlar kalıcı degrade başlar.
        assert_eq!(INITIAL_FPS, 60);
        assert_eq!(INITIAL_BITRATE, 8_000_000);
        let state = HostMediaState::new();
        let hooks = state.session_hooks();
        hooks.encoder.set_target_fps(INITIAL_FPS);
        hooks.encoder.set_target_bitrate(INITIAL_BITRATE);
        hooks.encoder.request_keyframe();
    }
}

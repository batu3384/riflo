import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../data/device_model.dart';
import '../data/session_bridge.dart';
import '../rust/api.dart';
import '../theme/riflo_theme.dart';
import 'audio/audio_playback_controller.dart';
import 'audio/pcm_audio_bridge.dart';
import 'cursor/remote_cursor.dart';
import 'reconnect_controller.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';
import 'session_chrome.dart';
import 'session_controller.dart';
import 'transfers/transfers_ui.dart';
import 'video/decoder_controller.dart';
import 'video/video_geometry.dart';
import 'video/video_stats.dart';
import 'video/video_texture_bridge.dart';

/// Gerçek client oturumu. Spike'ta kanitlanan MethodChannel→VideoToolbox ve
/// wire-frame forwarding zinciri Faz 3'te sertlestirildi:
///
/// - Forward/drop/reconfigure politikalari [DecoderController]'da — keyframe
///   gate fresh decoder'da resetlenir, reconfigure yalniz parametre seti
///   hash'i degisince (Swift DecodeEngine'de duzeltilen bug sinifi).
/// - Backpressure: kanal/decoder sikisirsa recovery — ilk keyframe'e kadar
///   drop + host'a CONTROL_REQUEST_KEYFRAME (bellekte sinirsiz birikme yok).
/// - Render ve input mapping ayni contain-fit rect'i paylasir (aspect korunur,
///   letterbox cubuklari input uretmez).
/// - Decode fps/latency/queue depth native sayaclardan overlay'e akar.
class RemoteSessionPage extends StatefulWidget {
  const RemoteSessionPage({
    super.key,
    required this.device,
    required this.onClose,
    this.videoBridge,
    this.sessionBridge,
    this.audioBridge,
    this.clipboardEnabled = true,
    this.clipboardEnabledProvider,
  });

  final RifloDevice device;
  final VoidCallback onClose;

  /// Test enjeksiyonu — null ise production MethodChannel bridge'i kurulur.
  final VideoTextureBridge? videoBridge;

  /// Test enjeksiyonu — null ise production FRB session bridge'i kurulur.
  final RifloSessionBridge? sessionBridge;

  /// Test enjeksiyonu — null ise production MethodChannel audio bridge'i.
  final PcmAudioBridge? audioBridge;

  /// Ayarlardaki pano paylaşımı tercihi oturum açılırken okunur. Kapalıysa
  /// client hem yerel panoyu göndermez hem uzak panoyu uygulamaz.
  final bool clipboardEnabled;

  /// Production shell directory'den canlı ayar okur; yoksa [clipboardEnabled]
  /// oturum açılışındaki sabit değer kullanılır.
  final bool Function()? clipboardEnabledProvider;

  @override
  State<RemoteSessionPage> createState() => _RemoteSessionPageState();
}

class _RemoteSessionPageState extends State<RemoteSessionPage> {
  late final VideoTextureBridge _bridge =
      widget.videoBridge ?? MethodChannelVideoBridge();
  final DecoderController _controller = DecoderController();
  final StatsSampler _sampler = StatsSampler();

  /// Faz 3 slice B: input/monitor/chat/pano/kalite orkestratori.
  late final SessionController _session = SessionController(
    bridge: widget.sessionBridge ?? const FrbSessionBridge(),
    hostIsWindows: widget.device.platform == DevicePlatform.windows,
    isOnlinePath: !widget.device.isOnline,
    clipboardEnabled: widget.clipboardEnabled,
    clipboardEnabledProvider: widget.clipboardEnabledProvider,
    microphoneSet: (enabled) => setMicrophoneEnabled(enabled: enabled),
  );

  /// Uzak ses playout zinciri — rust jitter/pacing ciktisini native render
  /// halkasina forward eder. Reconnect'te dokunulmaz: rust broadcast stream'i
  /// oturumlar ustu yasar, yeni oturumun frameleri ayni dinleyiciye duser.
  late final AudioPlaybackController _audio = AudioPlaybackController(
    bridge: widget.audioBridge ?? MethodChannelAudioBridge(),
    pcmStreamFactory: () => watchAudioPcm().map((dto) => dto.samples),
  );

  /// Klavye input'u bu node'a akar — oturum sayfasi acikken yazilan her tus
  /// uzak host'a gider (yazdirilabilirler unicode, kisayollar HID).
  final FocusNode _keyFocus = FocusNode(debugLabel: 'riflo-session-input');

  /// FAZ4-d reconnect state machine — timing/classification testlerde saf
  /// birim olarak dogrulanir; bu sayfa decoder reset + frame resubscribe
  /// tarafini besler.
  late final ReconnectController _reconnect;
  DateTime _connectStartedAt = DateTime.now();
  DateTime _lastWireAt = DateTime.fromMillisecondsSinceEpoch(0);

  StreamSubscription<FrameDto>? _frames;
  Timer? _statsTimer;
  int? _textureId;
  int _wireCount = 0;
  int _lastSeq = -1;
  int _seqGaps = 0;
  Rect _fitted = Rect.zero;
  Size _surfaceSize = Size.zero;
  String _status = '';
  bool _failed = false;
  bool _untrusted = false;

  /// Full chrome yalnız host ack/ilk frame sonrası açılır; stream nesnesinin
  /// yaratılması bağlantı kanıtı sayılmaz.
  bool _started = false;
  bool _closing = false;

  /// Platform channel'a gonderilmis, henuz native cevap donmemis frame
  /// cagri sayisi — sikisma olcumu. Native inFlight ile birlikte esas
  /// backpressure sinyali; sinirsiz artarsa bellek channel kuyrugunda sisiyor
  /// demektir.
  int _inFlightSends = 0;

  /// Bu esik uzerinde recovery: delta zincirini decode etmeye devam etmek
  /// hem israf hem bellek birikimi — ilk keyframe'e kadar drop etmek dogru.
  static const int _congestionThreshold = 8;

  /// Decode stall sayaci: wire akiyor ama decoded artmiyorsa decoder akisi
  /// yutmus olabilir (windows webui'de kanitlanan bug sinifi) — ardisik 3
  /// poll'de recovery tetiklenir.
  int _stalledPolls = 0;
  int _lastDecodedSample = -1;

  @override
  void initState() {
    super.initState();
    _reconnect = ReconnectController(
      attemptConnect: _attemptReconnect,
      onAttempt: (attempt) {
        _session.markReconnecting(attempt);
        if (mounted) setState(() => _status = S.reconnecting);
      },
      onConnected: () {
        _markSessionStarted();
        unawaited(_session.resendSessionState());
      },
      onFailed: (kind) {
        _session.markFailed();
        if (mounted) {
          setState(() {
            _failed = true;
            _untrusted = kind == ReconnectFailureKind.untrusted;
            _status = _untrusted ? S.untrustedHost : S.connectionFailed;
          });
        }
      },
    );
    unawaited(_connect());
  }

  Future<void> _connect() async {
    _connectStartedAt = DateTime.now();
    _lastWireAt = DateTime.fromMillisecondsSinceEpoch(0);
    _statsTimer?.cancel();
    _statsTimer = null;
    _session.markConnecting();
    setState(() {
      _started = false;
      _status = S.connectingTo(widget.device.displayName);
    });
    _controller.reset();
    _sampler.reset();
    _wireCount = 0;
    _lastSeq = -1;
    _seqGaps = 0;
    _inFlightSends = 0;
    _stalledPolls = 0;
    _lastDecodedSample = -1;
    try {
      _textureId = await _bridge.initialize();
    } catch (_) {
      // Native renderer plugin'i olmayan test target'inda wire sayimi yine calisir.
    }
    try {
      _frames = connectDevice(peerHex: widget.device.id).listen(
        _onWireFrame,
        onError: (Object error) {
          debugPrint('session stream error: $error');
          _session.markFailed();
          if (mounted) {
            setState(() {
              _failed = true;
              _untrusted = _looksUntrusted(error);
              _status = _untrusted ? S.untrustedHost : S.connectionFailed;
            });
          }
        },
      );
      _audio.start();
      _statsTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_pollStats()),
      );
    } catch (error) {
      debugPrint('session connect error: $error');
      _session.markFailed();
      if (mounted) {
        setState(() {
          _failed = true;
          _untrusted = _looksUntrusted(error);
          _status = _untrusted ? S.untrustedHost : S.connectionFailed;
        });
      }
    }
  }

  /// Host ack'i ya da ilk wire frame'i oturumun gerçekten kurulduğunun ilk
  /// kanıtıdır; stream nesnesinin yaratılması bağlantı kanıtı değildir.
  void _markSessionStarted() {
    if (_closing) return;
    // slice B katmanlari baglaninca baslar — event stream, pano pollu,
    // fps/bitrate/rtt sayaci. Rust baslatma hatasi input'u kirmasin diye
    // guard'li: session bridge rust'suz testlerde cagrilmaz.
    try {
      _session.start();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _started = true;
      _failed = false;
      _untrusted = false;
      _status = S.waitingForVideo;
    });
  }

  void _onWireFrame(FrameDto frame) {
    if (_closing) return;
    if (!_started) _markSessionStarted();
    _wireCount++;
    _lastWireAt = DateTime.now();
    _session.noteWireFrame(frame.data.length);
    if (_lastSeq >= 0 && frame.seq > _lastSeq + 1) {
      final missing = frame.seq - _lastSeq - 1;
      _seqGaps += missing;
      if (kDebugMode) {
        debugPrint('session sequence gap: +$missing total=$_seqGaps');
      }
    }
    if (frame.seq > _lastSeq) _lastSeq = frame.seq;

    final decision = _controller.decide(frame.data, keyframe: frame.keyframe);
    if (!decision.forward) return;

    _inFlightSends++;
    unawaited(
      _bridge
          .sendFrame(
            frame.data,
            keyframe: frame.keyframe,
            reconfigure: decision.reconfigure,
            seq: frame.seq,
          )
          .then((depth) {
            _inFlightSends--;
            // Native queue derinligi raporlaniyorsa onu da esik hesabina kat:
            // decoder ciktisi geride kaliyorsa kanal bos gorunse bile sikisma var.
            final effective = depth != null
                ? depth + _inFlightSends
                : _inFlightSends;
            if (effective >= _congestionThreshold) {
              _enterRecovery();
            }
          })
          .catchError((_) {
            _inFlightSends--;
          }),
    );
  }

  /// Recovery girisi — controller delta zincirini ilk keyframe'e kadar
  /// dusurur; host'a acil keyframe istegi bir kez gonderilir.
  void _enterRecovery() {
    _controller.enterRecovery();
    if (_controller.consumeKeyframeRequest()) {
      unawaited(requestKeyframe().catchError((_) {}));
    }
  }

  /// Reconnect denemesi — decoder/keyframe gate/frame subscription tamamen
  /// tazelenir. FRB connect stream'i bootstrap hatasini dondurmedigi icin
  /// kisa ack penceresi sonrasi rust slotundaki active/error durumu pollanir.
  Future<bool> _attemptReconnect() async {
    await _frames?.cancel();
    _frames = null;
    try {
      await disconnectDevice();
    } catch (_) {}
    _controller.reset();
    _sampler.reset();
    _wireCount = 0;
    _lastSeq = -1;
    _seqGaps = 0;
    _inFlightSends = 0;
    _connectStartedAt = DateTime.now();
    _lastWireAt = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      _frames = connectDevice(peerHex: widget.device.id).listen(_onWireFrame);
      // Relay/internet path'i LAN'dan yavas olabilir; tek kisa bekleme gecerli
      // connect'i yanlis negative sayar. 2.5sn icinde 500ms aralikla ack poll.
      for (var poll = 0; poll < 5; poll++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (await sessionIsActive()) return true;
      }
      _reconnect.failFastIfTerminal(await sessionConnectError());
    } catch (_) {}
    return false;
  }

  Future<void> _pollStats() async {
    if (!mounted || _closing) return;
    // İlk connect'te stream nesnesi bağlantı kanıtı değildir; host ack'i
    // session slot'una düşünce chrome ve session katmanları başlar.
    if (!_started) {
      try {
        if (await sessionIsActive()) _markSessionStarted();
      } catch (_) {}
    }
    // QUIC close + 5sn video-stall watchdog. Statik ekran capture'i bile
    // production encoderda periyodik kare akar; wire'in 5sn susmasi kopmadir.
    // İlk connect henüz ack almamışken de çalışır — aksi halde offline cihaz
    // watchdog penceresine hiç girmez.
    var dropped = false;
    try {
      // Slot henuz kurulmamisken ilk connect'in gecikmesi kopma sayilmaz;
      // close sinyali yalnizca daha once wire kurulmus oturumda drop kaniti.
      dropped = _wireCount > 0 && await sessionIsClosed();
    } catch (_) {}
    final silentFor = DateTime.now().difference(_lastWireAt);
    final initialTimeout =
        _wireCount == 0 &&
        DateTime.now().difference(_connectStartedAt) >
            const Duration(seconds: 8);
    if ((_wireCount > 0 && silentFor > const Duration(seconds: 5)) ||
        initialTimeout) {
      dropped = true;
    }
    if (dropped) _reconnect.connectionDropped();
    try {
      final counters = await _bridge.readCounters();
      if (counters == null) return;
      _sampler.sample(counters);

      // Stall tespiti: wire akiyorken decode uretimi durdu — decoder akisi
      // yutuyor olabilir. Keyframe istegiyle recovery dener; host zaten
      // periyodik keyframe uretir, istek recovery latency'sini kisaltir.
      if (_wireCount > 0 && counters.decoded == _lastDecodedSample) {
        _stalledPolls++;
        if (_stalledPolls >= 3) {
          _stalledPolls = 0;
          _enterRecovery();
        }
      } else {
        _stalledPolls = 0;
      }
      _lastDecodedSample = counters.decoded;

      if (mounted) setState(() {});
    } catch (_) {}
  }

  /// Input controller'in normalize geometrisini guncel video/surface
  /// olculeriyle besler. Listener fit edilmis video rect'ini birebir kaplar —
  /// letterbox cubuklari hit-region disinda kaldigindan input uretmez (ledger
  /// referansi: cubuklardaki noktalar input uretmez). Surukleme kenardan disari
  /// tasarsa pointer-capture sayesinde event gelmeye devam eder ve wire
  /// normalizasyonu kenara clamp'lenir (apple drag-edge parity).
  void _syncInputGeometry() {
    final counters = _sampler.latest;
    if (counters == null || counters.width <= 0 || counters.height <= 0) {
      return;
    }
    _session.input
      ..videoWidth = counters.width.toDouble()
      ..videoHeight = counters.height.toDouble()
      ..surfaceWidth = _fitted.width
      ..surfaceHeight = _fitted.height;
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _reconnect.cancel(userInitiated: true);
    // host'ta basili tus/dugme kalmamali — kapanis once release gonderir
    _session.releaseAllInputs();
    await _frames?.cancel();
    _statsTimer?.cancel();
    try {
      await _bridge.shutdown();
    } catch (_) {}
    unawaited(_audio.dispose());
    try {
      await disconnectDevice();
    } catch (_) {}
    widget.onClose();
  }

  @override
  void dispose() {
    _closing = true;
    unawaited(_frames?.cancel() ?? Future<void>.value());
    _statsTimer?.cancel();
    _keyFocus.dispose();
    _session.dispose();
    unawaited(_bridge.shutdown().catchError((_) {}));
    unawaited(_audio.dispose());
    unawaited(disconnectDevice().catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final counters = _sampler.latest;
    final hasVideo =
        _textureId != null &&
        counters != null &&
        counters.width > 0 &&
        counters.height > 0;
    return Scaffold(
      backgroundColor: RifloColors.sessionBlack,
      // Klavye yakalama: oturum acikken keyboard-page tuslari uzak host'a
      // akar; unicode metin tuslari host duzeninden bagimsiz karakter basar.
      // Fokus kaybinda (orn. sohbet paneli acilinca) basili tuslar birakilir —
      // host'ta "shift basili kaldi" sinifi bug olmaz.
      body: Focus(
        focusNode: _keyFocus,
        autofocus: true,
        onFocusChange: (focused) {
          if (!focused) _session.releaseAllInputs();
        },
        onKeyEvent: (node, event) => _session.input.keyEvent(event),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: hasVideo
                  ? LayoutBuilder(
                      builder: (context, constraints) {
                        _surfaceSize = constraints.biggest;
                        _fitted = fitContain(
                          videoWidth: counters.width.toDouble(),
                          videoHeight: counters.height.toDouble(),
                          surfaceWidth: _surfaceSize.width,
                          surfaceHeight: _surfaceSize.height,
                        );
                        _syncInputGeometry();
                        return Listener(
                          // slice B input katmani: normalize 0..65535 wire
                          // koordinati, dugme diff'leme, scroll accumulator —
                          // immeadiate gonderim, batching yok.
                          onPointerHover: (event) =>
                              _session.input.pointerMove(event.localPosition),
                          onPointerMove: (event) =>
                              _session.input.pointerMove(event.localPosition),
                          onPointerDown: (event) =>
                              _session.input.pointerDown(event),
                          onPointerUp: (event) =>
                              _session.input.pointerUp(event),
                          onPointerSignal: (event) {
                            if (event is PointerScrollEvent) {
                              _session.input.pointerScroll(
                                event.scrollDelta,
                                precise:
                                    event.kind == PointerDeviceKind.trackpad,
                              );
                            }
                          },
                          // Letterbox'li contain-fit: texture widget aspect'i
                          // koruyarak ortalanir — esneyen spike davranisi yok.
                          child: SizedBox(
                            width: _fitted.width,
                            height: _fitted.height,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Texture(textureId: _textureId!),
                                RemoteCursorOverlay(
                                  controller: _session.cursor,
                                  width: _fitted.width,
                                  height: _fitted.height,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!_failed)
                          const SizedBox(
                            width: 34,
                            height: 34,
                            child: CircularProgressIndicator(
                              color: RifloColors.accent,
                              strokeWidth: 2.5,
                            ),
                          ),
                        if (!_failed) const SizedBox(height: 18),
                        Text(
                          _status,
                          style: RifloTypography.body.copyWith(
                            color: RifloColors.textSecondary,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        if (kDebugMode && _wireCount > 0) ...[
                          const SizedBox(height: 8),
                          Text(
                            'wire=$_wireCount decoded=${counters?.decoded ?? 0}',
                            style: RifloTypography.statsMono.copyWith(
                              color: RifloColors.textTertiary,
                            ),
                          ),
                        ],
                        if (_failed) ...[
                          const SizedBox(height: 16),
                          if (_untrusted)
                            RifloButton(
                              label: S.backToDevices,
                              prominent: true,
                              onPressed: _close,
                            )
                          else
                            RifloButton(
                              label: S.tryAgain,
                              prominent: true,
                              onPressed: () {
                                _reconnect.reset();
                                setState(() {
                                  _failed = false;
                                  _untrusted = false;
                                });
                                unawaited(_connect());
                              },
                            ),
                        ],
                      ],
                    ),
            ),
            // slice B chrome: cihaz adi + canli istatistik + kalite secici +
            // monitor picker + sohbet + baglantiyi kes.
            if (_started)
              Positioned.fill(
                child: SessionChromeAutoHide(
                  enabled: _started,
                  child: SessionChrome(
                    controller: _session,
                    audio: _audio,
                    deviceName: widget.device.displayName,
                    onDisconnect: _close,
                    onSendFiles: () async {
                      final paths = await pickLocalFiles();
                      if (paths.isNotEmpty) {
                        unawaited(_session.transfers.sendFiles(paths));
                      }
                    },
                    onBrowseFiles: () {
                      unawaited(
                        showDialog<void>(
                          context: context,
                          builder: (_) =>
                              RemoteFileBrowser(controller: _session.transfers),
                        ),
                      );
                    },
                  ),
                ),
              )
            else
              Positioned(
                top: RifloSpacing.toolbarTopOffset,
                left: 0,
                right: 0,
                child: Center(
                  child: GlassSurface(
                    shape: RifloRadius.capsule,
                    padding: const EdgeInsets.symmetric(
                      horizontal: RifloSpacing.toolbarPaddingH,
                      vertical: RifloSpacing.toolbarPaddingV,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        StatusDot(
                          color: sessionPhaseDotColor(_session.phase),
                          pulsing: _session.phase == SessionPhase.connecting,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          widget.device.displayName,
                          style: RifloTypography.calloutSemibold,
                        ),
                        const SizedBox(width: RifloSpacing.toolbarSpacing),
                        Pressable(
                          onPressed: _close,
                          child: const GlassCircle(
                            size: 32,
                            child: Icon(
                              Icons.close,
                              size: 15,
                              color: RifloColors.textBright,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // reconnecting gostergesi — yalniz reconnect fazinda; connecting/
            // failed merkez durum katmanina aittir (cakisma yok).
            AnimatedBuilder(
              animation: _session,
              builder: (context, _) =>
                  _session.phase == SessionPhase.reconnecting
                  ? SessionStatusOverlay(
                      controller: _session,
                      deviceName: widget.device.displayName,
                      onDisconnect: _close,
                    )
                  : const SizedBox.shrink(),
            ),
            // FAZ4-d transfer toast + remote browser/upload actionlari.
            if (_started) ...[
              Positioned(
                left: 12,
                bottom: 10,
                child: TransferToast(controller: _session.transfers),
              ),
            ],
            // Decode saglik overlay'i — fps / latency / queue depth native
            // sayaclardan; wire tarafi dart sayaclarindan.
            if (kDebugMode && hasVideo)
              Positioned(
                right: 12,
                bottom: 10,
                child: GlassSurface(
                  shape: RifloRadius.capsule,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Text(
                    _statsLine(counters),
                    style: RifloTypography.statsMono.copyWith(
                      color: RifloColors.textTertiary,
                      fontSize: 10,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _statsLine(DecodeCounters counters) {
    final fps = _sampler.decodeFps.toStringAsFixed(0);
    final latencyMs = (counters.avgLatencyUs / 1000).toStringAsFixed(1);
    final parts = <String>[
      '${fps}fps',
      '${latencyMs}ms',
      'q=${counters.inFlight}',
    ];
    return parts.join(' · ');
  }
}

bool _looksUntrusted(Object error) {
  final text = '$error'.toLowerCase();
  return text.contains('untrusted') ||
      text.contains('auth') ||
      text.contains('trust');
}

/// Oturum chrome'unun native auto-hide davranisi: 4sn hareketsizlikte gizlenir,
/// pointer ust 64px bolgeye girince geri gelir; connecting fazinda ve popover
/// acikken gorunur kalir. Widget testlerde timer dogrudan pompalanabilir.
class SessionChromeAutoHide extends StatefulWidget {
  const SessionChromeAutoHide({
    super.key,
    required this.child,
    required this.enabled,
  });

  final Widget child;
  final bool enabled;

  @override
  State<SessionChromeAutoHide> createState() => _SessionChromeAutoHideState();
}

class _SessionChromeAutoHideState extends State<SessionChromeAutoHide> {
  Timer? _hideTimer;
  bool _visible = true;
  bool _pointerInTop = false;

  @override
  void initState() {
    super.initState();
    glassPopoverDepth.addListener(_syncVisibility);
    _scheduleHide();
  }

  @override
  void dispose() {
    glassPopoverDepth.removeListener(_syncVisibility);
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!widget.enabled) return;
    _hideTimer = Timer(RifloMotion.chromeHideDelay, _hideIfAllowed);
  }

  void _hideIfAllowed() {
    if (!mounted || _pointerInTop || glassPopoverDepth.value > 0) return;
    setState(() => _visible = false);
  }

  void _syncVisibility() {
    if (glassPopoverDepth.value > 0) {
      _hideTimer?.cancel();
      if (!_visible) setState(() => _visible = true);
    } else {
      _scheduleHide();
    }
  }

  void _enterTop() {
    _pointerInTop = true;
    _hideTimer?.cancel();
    if (!_visible) setState(() => _visible = true);
  }

  void _exitTop() {
    _pointerInTop = false;
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 64,
          child: MouseRegion(
            onEnter: (_) => _enterTop(),
            onExit: (_) => _exitTop(),
            child: const SizedBox.expand(),
          ),
        ),
        Positioned(
          top: RifloSpacing.toolbarTopOffset,
          left: 0,
          right: 0,
          child: AnimatedSlide(
            offset: _visible ? Offset.zero : const Offset(0, -1.4),
            duration: RifloMotion.snappy,
            child: AnimatedOpacity(
              opacity: _visible ? 1 : 0,
              duration: RifloMotion.snappy,
              child: IgnorePointer(ignoring: !_visible, child: widget.child),
            ),
          ),
        ),
      ],
    );
  }
}

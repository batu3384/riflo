import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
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
import 'window_chrome.dart';
import 'window_fullscreen_controller.dart';

/// Gerçek client oturumu. Spike'ta kanitlanan MethodChannel→VideoToolbox ve
/// wire-frame forwarding zinciri Faz 3'te sertlestirildi:
///
/// - Forward/drop/reconfigure politikalari [DecoderController]'da — keyframe
///   gate fresh decoder'da resetlenir, reconfigure yalniz parametre seti
///   hash'i degisince (Swift DecodeEngine'de duzeltilen bug sinifi).
/// - Backpressure: kanal/decoder sikisirsa recovery — ilk keyframe'e kadar
///   drop + host'a CONTROL_REQUEST_KEYFRAME (bellekte sinirsiz birikme yok).
/// - Render ve input mapping ayni canonical viewport transform'unu paylasir
///   (fit/actual/stretch + zoom/pan; letterbox cubuklari hover input uretmez).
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
    this.onVideoReadyChanged,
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
  final ValueChanged<bool>? onVideoReadyChanged;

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

  /// Windows borderless fullscreen koprusu. MethodChannel yalniz Windows
  /// runner'da vardir; diger platformlarda controller unsupported kalir ve
  /// hicbir UI/klavye davranisi degismez. Pencere durumu session widget'indan
  /// uzun omurludur — shared instance kullanilir; reconnect/session churn'unda
  /// dispose yarisi olusmaz ve exit her zaman native'e ulasir.
  final WindowFullscreenController _windowFullscreen =
      WindowFullscreenController.shared;

  /// Down'i yerel yakalanan shortcut tuslarinin up/repeat eventleri de uzaga
  /// kacmaz; aksi halde host yarim key-pair gorur.
  final Set<PhysicalKeyboardKey> _capturedShortcutKeys = {};

  /// Middle-drag pan state'i. Pointer id ile takip edilir; coklu dokunma/
  /// fare karisiminda yanlis pointer'in delta'si pan'a karismaz.
  int? _panPointer;
  Offset _lastPanPosition = Offset.zero;

  /// FAZ4-d reconnect state machine — timing/classification testlerde saf
  /// birim olarak dogrulanir; bu sayfa decoder reset + frame resubscribe
  /// tarafini besler.
  late final ReconnectController _reconnect;
  DateTime _connectStartedAt = DateTime.now();
  DateTime _lastWireAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastGeometryChange = DateTime.fromMillisecondsSinceEpoch(0);

  /// Connect/reconnect generation'ı. FRB cancellation event loop timing'ine
  /// bağlı olduğundan eski subscription bir süre daha event teslim edebilir;
  /// stale teslimat yeni oturumun sequence/backpressure state'ini kirletmez.
  int _connectSerial = 0;

  StreamSubscription<FrameDto>? _frames;
  Timer? _statsTimer;
  Timer? _firstVideoStatsTimer;
  int _firstVideoStatsPolls = 0;
  int? _textureId;
  int _wireCount = 0;
  int _lastSeq = -1;
  int _seqGaps = 0;
  Size _surfaceSize = Size.zero;

  /// Her connect/reconnect video ilk-kare fade animasyonunu yeniden baslatir.
  int _videoRevealGeneration = 0;
  String _status = '';
  bool _failed = false;
  bool _untrusted = false;

  /// Full chrome yalnız host ack/ilk frame sonrası açılır; stream nesnesinin
  /// yaratılması bağlantı kanıtı sayılmaz.
  bool _started = false;
  bool _videoReady = false;
  Timer? _videoStartupTimer;
  DateTime? _lastStartupKeyframeRequest;
  bool _closing = false;

  /// Platform channel'a gonderilmis, henuz native cevap donmemis frame
  /// cagri sayisi — sikisma olcumu. Native inFlight ile birlikte esas
  /// backpressure sinyali; sinirsiz artarsa bellek channel kuyrugunda sisiyor
  /// demektir.
  int _inFlightSends = 0;

  /// Bu esik uzerinde recovery: delta zincirini decode etmeye devam etmek
  /// hem israf hem bellek birikimi — ilk keyframe'e kadar drop etmek dogru.
  static const int _congestionThreshold = 8;

  /// Resize/fullscreen sırasında raster ve input geometry kısa süreliğine
  /// yeniden oturur. Bu pencerede video sessizliği/decoder stall'ı bağlantı
  /// kopması sayılmaz; QUIC close sinyali grace'den etkilenmez.
  static const Duration _geometrySettlingGrace = Duration(seconds: 3);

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
        if (_videoReady) widget.onVideoReadyChanged?.call(false);
        _session.markReconnecting(attempt);
        if (mounted) {
          setState(() {
            _videoReady = false;
            _status = S.reconnecting;
          });
        }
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
            _status = _connectionFailureText(kind);
          });
        }
      },
    );
    _windowFullscreen.addListener(_syncCaptionStripVisibility);
    _syncCaptionStripVisibility();
    unawaited(_windowFullscreen.start());
    unawaited(_connect());
  }

  /// Önceki wire bağlantısını sahiplik sırasıyla söndürür: önce rust handshake/
  /// session invalidate edilir, sonra Dart subscription kapatılır. Ters sırada
  /// sessiz bir stream'de cancel, rust tarafı close postlayana kadar asılı
  /// kalabilir. Timeout yalnızca son çaredir; serial gate stale eventleri yine
  /// de güvenli şekilde yok sayar.
  Future<void> _teardownWireConnection() async {
    try {
      await disconnectDevice().timeout(const Duration(seconds: 2));
    } catch (_) {}
    final subscription = _frames;
    _frames = null;
    if (subscription != null) {
      try {
        await subscription.cancel().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }

  StreamSubscription<FrameDto> _listenToFrames(
    int serial, {
    void Function(Object error)? onError,
  }) {
    return connectDevice(peerHex: widget.device.id).listen(
      (frame) {
        if (serial == _connectSerial && !_closing) _onWireFrame(frame);
      },
      onError: onError == null
          ? null
          : (Object error) {
              if (serial == _connectSerial && !_closing) onError(error);
            },
    );
  }

  Future<void> _connect() async {
    final serial = ++_connectSerial;
    _connectStartedAt = DateTime.now();
    _lastWireAt = DateTime.fromMillisecondsSinceEpoch(0);
    _statsTimer?.cancel();
    _statsTimer = null;
    _firstVideoStatsTimer?.cancel();
    _firstVideoStatsTimer = null;
    _firstVideoStatsPolls = 0;
    _session.markConnecting();
    _videoStartupTimer?.cancel();
    _videoStartupTimer = null;
    _lastStartupKeyframeRequest = null;
    setState(() {
      _started = false;
      _videoReady = false;
      _status = S.connectingTo(widget.device.displayName);
    });
    _controller.reset();
    _sampler.reset();
    _videoRevealGeneration++;
    _wireCount = 0;
    _lastSeq = -1;
    _seqGaps = 0;
    _inFlightSends = 0;
    _stalledPolls = 0;
    _lastDecodedSample = -1;
    await _teardownWireConnection();
    if (_closing || serial != _connectSerial) return;
    try {
      await _bridge.shutdown();
      _textureId = await _bridge.initialize();
    } catch (_) {
      // Native renderer plugin'i olmayan test target'inda wire sayimi yine calisir.
    }
    if (_closing || serial != _connectSerial) return;
    try {
      _frames = _listenToFrames(
        serial,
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
    if (_closing || _failed) return;
    // slice B katmanlari baglaninca baslar — event stream, pano pollu,
    // fps/bitrate/rtt sayaci. Rust baslatma hatasi input'u kirmasin diye
    // guard'li: session bridge rust'suz testlerde cagrilmaz.
    try {
      _session.start();
    } catch (_) {}
    if (!mounted) return;
    final serial = _connectSerial;
    _videoStartupTimer ??= Timer(const Duration(seconds: 12), () {
      if (!mounted ||
          _closing ||
          serial != _connectSerial ||
          _failed ||
          _videoReady) {
        return;
      }
      _session.markFailed();
      setState(() {
        _started = false;
        _failed = true;
        _status = S.videoStartupFailed;
      });
      unawaited(_teardownWireConnection());
    });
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
    if (_wireCount == 1) {
      _scheduleFirstVideoStatsPoll();
    }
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
    final serial = ++_connectSerial;
    await _teardownWireConnection();
    if (_closing || serial != _connectSerial) return false;
    _controller.reset();
    _sampler.reset();
    _firstVideoStatsTimer?.cancel();
    _firstVideoStatsTimer = null;
    _firstVideoStatsPolls = 0;
    _videoRevealGeneration++;
    _videoStartupTimer?.cancel();
    _videoStartupTimer = null;
    _lastStartupKeyframeRequest = null;
    _videoReady = false;
    _wireCount = 0;
    _lastSeq = -1;
    _seqGaps = 0;
    _inFlightSends = 0;
    _connectStartedAt = DateTime.now();
    _lastWireAt = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      await _bridge.shutdown();
      _textureId = await _bridge.initialize();
      if (_closing || serial != _connectSerial) return false;
      _frames = _listenToFrames(serial);
      // Deneme sahiplik açısından bounded olmalı: eski rust handshake'i hâlâ
      // uçarken zincir yeni deneme başlatırsa host'ta paralel accept/session
      // A reconnect can also require consent; allow the entire host ACK window.
      for (var poll = 0; poll < 80; poll++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (_closing || serial != _connectSerial) return false;
        if (await sessionIsActive()) return true;
        final connectError = await sessionConnectError();
        if (connectError.isNotEmpty) {
          _reconnect.failFastIfTerminal(connectError);
          await _teardownWireConnection();
          return false;
        }
      }
      await _teardownWireConnection();
    } catch (_) {}
    return false;
  }

  /// İlk wire frame sonrasi native decode boyutlarini 1sn'lik duzenli stats
  /// tick'inden once yakalar. Birkac kisa retry decode worker'in normal
  /// scheduling gecikmesini kapsar; boyutlar cikar cikmaz duzenli poll devralir.
  void _scheduleFirstVideoStatsPoll() {
    _firstVideoStatsTimer?.cancel();
    if (_firstVideoStatsPolls >= 5) return;
    _firstVideoStatsPolls++;
    _firstVideoStatsTimer = Timer(const Duration(milliseconds: 80), () {
      if (!mounted || _closing) return;
      unawaited(
        _pollStats().whenComplete(() {
          if (!mounted || _closing) return;
          final counters = _sampler.latest;
          final hasDimensions =
              counters != null && counters.width > 0 && counters.height > 0;
          if (!hasDimensions) _scheduleFirstVideoStatsPoll();
        }),
      );
    });
  }

  Future<void> _pollStats() async {
    if (!mounted || _closing || _failed) return;
    final serial = _connectSerial;
    final reconnecting = _reconnect.active || _reconnect.inFlight;
    // İlk connect'te stream nesnesi bağlantı kanıtı değildir; host ack'i
    // session slot'una düşünce chrome ve session katmanları başlar.
    if (!_started) {
      try {
        if (await sessionIsActive() && serial == _connectSerial) {
          _markSessionStarted();
        }
      } catch (_) {}
    }

    var dropped = false;
    // FRB stream bootstrap hatasını Dart error callback'ine taşımaz; rust
    // error slot'u ilk connect'in offline/untrusted sonucunu burada görünür
    // kılar. Network hatası reconnect zincirine, terminal auth hatası ise
    // retry edilmeyen failure UI'ya gider.
    if (!_started && !reconnecting && !_failed) {
      try {
        final connectError = await sessionConnectError();
        if (!mounted || _closing || serial != _connectSerial) return;
        if (connectError.isNotEmpty) {
          final kind = classifyReconnectError(connectError);
          if (kind == ReconnectFailureKind.network) {
            dropped = true;
          } else {
            _session.markFailed();
            if (mounted) {
              setState(() {
                _failed = true;
                _untrusted = kind == ReconnectFailureKind.untrusted;
                _status = _connectionFailureText(kind);
              });
            }
            return;
          }
        }
      } catch (_) {}
    }

    try {
      // Slot henuz kurulmamisken ilk connect'in gecikmesi kopma sayilmaz;
      // close sinyali yalnizca daha once wire kurulmus oturumda drop kaniti.
      dropped = dropped || (_wireCount > 0 && await sessionIsClosed());
    } catch (_) {}
    if (!mounted || _closing || serial != _connectSerial) return;
    final now = DateTime.now();
    final geometrySettling =
        now.difference(_lastGeometryChange) < _geometrySettlingGrace;
    final silentFor = now.difference(_lastWireAt);
    // Host ack timeout'u rust tarafında 35sn (approval akışı). 8sn'lik eski
    // eşik meşru onay bekleyen connect'i yanlış negative sayıp zincirin
    // parallel attempt üretmesine zemin hazırlıyordu.
    final initialTimeout =
        _wireCount == 0 &&
        now.difference(_connectStartedAt) > const Duration(seconds: 40);
    if ((_wireCount > 0 &&
            silentFor > const Duration(seconds: 5) &&
            !geometrySettling) ||
        initialTimeout) {
      dropped = true;
    }
    // Terminal failure gerçekten terminaldir: stats timer yaşamaya devam etse
    // bile kapalı oturum her poll'de yeni reconnect zinciri doğuramaz.
    if (dropped && !_failed && !reconnecting && (!_started || _videoReady)) {
      _reconnect.connectionDropped();
    }
    try {
      DecodeCounters? counters;
      try {
        counters = await _bridge.readCounters();
      } catch (_) {
        // A missing renderer response still counts against the startup deadline.
      }
      if (!mounted || _closing || serial != _connectSerial) return;
      if (counters != null) _sampler.sample(counters);
      if (!_failed && !reconnecting && _started && !_videoReady) {
        if (_wireCount > 0 &&
            _textureId != null &&
            counters != null &&
            counters.decoded > 0 &&
            counters.width > 0 &&
            counters.height > 0) {
          _videoReady = true;
          _videoStartupTimer?.cancel();
          _videoStartupTimer = null;
          widget.onVideoReadyChanged?.call(true);
        } else if (_lastStartupKeyframeRequest == null ||
            now.difference(_lastStartupKeyframeRequest!) >=
                const Duration(seconds: 2)) {
          _lastStartupKeyframeRequest = now;
          unawaited(requestKeyframe().catchError((_) {}));
        }
      }
      if (counters == null) return;

      // Stall tespiti: wire akiyorken decode uretimi durdu — decoder akisi
      // yutuyor olabilir. Reconnect/terminal failure ve geometry settling
      // sırasında sayaç beslenmez; aksi halde recovery watchdog'u ölü oturumu
      // tekrar tekrar canlandırmaya çalışır.
      final stallEligible =
          _wireCount > 0 && !reconnecting && !_failed && !geometrySettling;
      if (stallEligible && counters.decoded == _lastDecodedSample) {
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

  /// Viewport ve input controller'i guncel video/surface olculeriyle besler.
  /// Render'in kullandigi transform degil ikinci bir hesap burada yapilmaz;
  /// [VideoViewportController.transform] render, input ve cursor icin tek
  /// kanonik kaynaktir.
  void _syncInputGeometry() {
    final counters = _sampler.latest;
    if (counters == null || counters.width <= 0 || counters.height <= 0) {
      return;
    }
    _session.viewport.updateGeometry(
      videoSize: Size(counters.width.toDouble(), counters.height.toDouble()),
      surfaceSize: _surfaceSize,
    );
    // Legacy fallback alanlari da tam surface ile beslenir; canonical viewport
    // bagli oldugundan production mapping bunlari kullanmaz.
    _session.input
      ..videoWidth = counters.width.toDouble()
      ..videoHeight = counters.height.toDouble()
      ..surfaceWidth = _surfaceSize.width
      ..surfaceHeight = _surfaceSize.height;
  }

  /// `window_chrome.dart` disari kapali ama fullscreen overlay modu icin
  /// hazir notifier expose ediyor. Session controller state'i tek yazaridir;
  /// boylece 38px caption strip tam ekranda cizilmez ve child tam yukselir.
  void _syncCaptionStripVisibility() {
    windowsCaptionStripVisible.value = !_windowFullscreen.isFullscreen;
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _connectSerial++;
    _reconnect.cancel(userInitiated: true);
    // host'ta basili tus/dugme kalmamali — kapanis once release gonderir
    _session.releaseAllInputs();
    // Session chrome kapaninca F11 yakalayicisi da yok olur; kullaniciyi
    // controlsuz borderless fullscreen'de birakmamak icin once restore et.
    if (_windowFullscreen.isFullscreen) {
      await _windowFullscreen.exitFullscreen();
    }
    _statsTimer?.cancel();
    _firstVideoStatsTimer?.cancel();
    try {
      await _bridge.shutdown();
    } catch (_) {}
    unawaited(_audio.dispose());
    await _teardownWireConnection();
    widget.onClose();
  }

  @override
  void dispose() {
    _closing = true;
    _connectSerial++;
    _statsTimer?.cancel();
    _firstVideoStatsTimer?.cancel();
    _videoStartupTimer?.cancel();
    if (_windowFullscreen.isFullscreen) {
      unawaited(_windowFullscreen.exitFullscreen());
    }
    _windowFullscreen.removeListener(_syncCaptionStripVisibility);
    windowsCaptionStripVisible.value = true;
    _keyFocus.dispose();
    _session.dispose();
    unawaited(_bridge.shutdown().catchError((_) {}));
    unawaited(_audio.dispose());
    unawaited(_teardownWireConnection());
    super.dispose();
  }

  bool _matchesFullscreenShortcut(KeyEvent event) {
    if (!_windowFullscreen.isSupported) return false;
    return isFullscreenShortcut(
      event.logicalKey,
      controlPressed: HardwareKeyboard.instance.isControlPressed,
      altPressed: HardwareKeyboard.instance.isAltPressed,
    );
  }

  /// Klavye once yerel window kisayollarina bakar; yakalanmayan her sey
  /// degismeden remote input pipeline'ina akar. Escape burada bilincle
  /// yakalanmaz — uzak oturuma aittir.
  KeyEventResult _handleKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent && _matchesFullscreenShortcut(event)) {
      _capturedShortcutKeys.add(event.physicalKey);
      unawaited(_windowFullscreen.toggleFullscreen());
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent &&
        (_capturedShortcutKeys.contains(event.physicalKey) ||
            _matchesFullscreenShortcut(event))) {
      // Tekrarli down fullscreen'i defalarca toggle etmesin; fakat uzaga da
      // kacmasin (down zaten local tuketildi).
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent &&
        _capturedShortcutKeys.remove(event.physicalKey)) {
      return KeyEventResult.handled;
    }
    return _session.input.keyEvent(event);
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (event.buttons & kMiddleMouseButton != 0 && _session.viewport.canPan) {
      _panPointer = event.pointer;
      _lastPanPosition = event.localPosition;
      return;
    }
    _session.input.pointerDown(event);
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer == _panPointer) {
      final delta = event.localPosition - _lastPanPosition;
      _lastPanPosition = event.localPosition;
      _session.viewport.panBy(delta);
      return;
    }
    _session.input.pointerMove(event.localPosition);
  }

  void _endPanPointer(int pointer) {
    if (_panPointer == pointer) _panPointer = null;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (HardwareKeyboard.instance.isControlPressed) {
      _session.viewport.zoomAt(
        zoomFactorForScrollDelta(event.scrollDelta.dy),
        event.localPosition,
      );
      return;
    }
    _session.input.pointerScroll(
      event.scrollDelta,
      precise: event.kind == PointerDeviceKind.trackpad,
    );
  }

  /// Video surface'i — canonical viewport transform'un tek tuketildigi yer.
  /// Texture ve cursor video-piksel uzayinda birlikte olceklendigi icin cursor
  /// pozisyonu/shape'i zoom, pan, actual-size ve stretch'te render ile ayrilmaz.
  Widget _buildVideoSurface(DecodeCounters counters) {
    return AnimatedBuilder(
      animation: _session.viewport,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final newSurfaceSize = constraints.biggest;
          if (newSurfaceSize != _surfaceSize) {
            _surfaceSize = newSurfaceSize;
            _lastGeometryChange = DateTime.now();
          }
          _syncInputGeometry();
          final viewport = _session.viewport.transform;
          if (!viewport.isValid) return const SizedBox.shrink();
          final videoWidth = counters.width.toDouble();
          final videoHeight = counters.height.toDouble();
          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerHover: (event) =>
                _session.input.pointerMove(event.localPosition),
            onPointerMove: _handlePointerMove,
            onPointerDown: _handlePointerDown,
            onPointerUp: (event) {
              if (event.pointer == _panPointer) {
                _endPanPointer(event.pointer);
                return;
              }
              _session.input.pointerUp(event);
            },
            onPointerCancel: (event) => _endPanPointer(event.pointer),
            onPointerSignal: _handlePointerSignal,
            child: SizedBox.expand(
              child: ClipRect(
                // Transform'in tight surface constraint'i video cocuguna
                // sizdirilmaz; OverflowBox video-pixel uzayinin gercek
                // olculerini korur. Aksi halde zoom/actual/stretch'te texture
                // surface boyutuna zorlanir ve canonical rect bozulur.
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: 0,
                  maxWidth: double.infinity,
                  minHeight: 0,
                  maxHeight: double.infinity,
                  child: Transform.translate(
                    offset: viewport.videoRect.topLeft,
                    child: Transform.scale(
                      scaleX: viewport.scaleX,
                      scaleY: viewport.scaleY,
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: videoWidth,
                        height: videoHeight,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Texture(textureId: _textureId!),
                            RemoteCursorOverlay(
                              controller: _session.cursor,
                              width: videoWidth,
                              height: videoHeight,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// macOS SessionStatusOverlay connecting kartinin Flutter karsiligi:
  /// cihaz ikonu + ilerleme + baslik + ag detayi + cancel. Failed durum da
  /// ayni kart yuzeyini kullanir; boylece ilk baglanti ve hata sunumu bir
  /// birinden gorsel olarak kopmaz.
  Widget _buildStatusCard(DecodeCounters? counters) {
    final detail = _started
        ? sessionText(
            'Ekran akışı başlatılıyor.',
            'Starting the screen stream.',
          )
        : widget.device.isPaired
        ? sessionText(
            'Onay istenirse karşı cihazda İzin Ver’i seçin.',
            'If prompted, select Allow on the other device.',
          )
        : widget.device.isOnline
        ? sessionText('Yerel ağ', 'Local network')
        : sessionText(
            'İnternet üzerinden — biraz sürebilir',
            'Over the internet — this may take a while',
          );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: GlassSurface(
          radius: RifloRadius.card,
          shadows: RifloGlass.cardShadow,
          padding: const EdgeInsets.all(26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlassCircle(
                size: 52,
                child: Icon(
                  widget.device.icon,
                  size: 24,
                  color: RifloColors.accent,
                ),
              ),
              const SizedBox(height: 14),
              if (!_failed)
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    color: RifloColors.textBright,
                    strokeWidth: 2.4,
                  ),
                )
              else
                Icon(
                  _untrusted
                      ? Icons.lock_outline_rounded
                      : Icons.cloud_off_rounded,
                  size: 30,
                  color: RifloColors.warning,
                ),
              const SizedBox(height: 12),
              Text(
                _status,
                style: RifloTypography.headline.copyWith(
                  color: RifloColors.textBright,
                ),
                textAlign: TextAlign.center,
              ),
              if (!_failed) ...[
                const SizedBox(height: 6),
                Text(
                  detail,
                  style: RifloTypography.callout.copyWith(
                    color: RifloColors.textSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (kDebugMode && _wireCount > 0) ...[
                const SizedBox(height: 8),
                Text(
                  'wire=$_wireCount decoded=${counters?.decoded ?? 0}',
                  style: RifloTypography.statsMono.copyWith(
                    color: RifloColors.textTertiary,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              if (!_failed)
                RifloButton(label: S.cancel, onPressed: _close)
              else if (_untrusted)
                RifloButton(
                  label: S.backToDevices,
                  prominent: true,
                  onPressed: _close,
                )
              else
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    RifloButton(label: S.close, onPressed: _close),
                    const SizedBox(width: 10),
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
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final counters = _sampler.latest;
    final hasVideo =
        _videoReady &&
        !_failed &&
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
        onKeyEvent: (node, event) =>
            hasVideo ? _handleKeyEvent(event) : KeyEventResult.ignored,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: hasVideo
                  ? TweenAnimationBuilder<double>(
                      key: ValueKey('video-reveal-$_videoRevealGeneration'),
                      tween: Tween(begin: 0.0, end: 1.0),
                      duration: RifloMotion.snappy,
                      builder: (context, opacity, child) {
                        // Opacity layer'i yalnizca ilk-kare fade'i surerken
                        // kalir; animasyon bitince video pipeline ekstra
                        // compositing katmani tasimaz.
                        if (opacity >= 0.999) return child!;
                        return Opacity(opacity: opacity, child: child);
                      },
                      child: _buildVideoSurface(counters),
                    )
                  : _session.phase == SessionPhase.reconnecting
                  ? const SizedBox.shrink()
                  : _buildStatusCard(counters),
            ),
            // slice B chrome: cihaz adi + canli istatistik + kalite secici +
            // monitor picker + sohbet + baglantiyi kes.
            if (hasVideo)
              Positioned.fill(
                child: SessionChromeAutoHide(
                  enabled: _started,
                  child: SessionChrome(
                    controller: _session,
                    audio: _audio,
                    deviceName: widget.device.displayName,
                    fullscreen: _windowFullscreen,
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
                          color: sessionPhaseDotColor(
                            _failed
                                ? SessionPhase.failed
                                : SessionPhase.connecting,
                          ),
                          pulsing: !_failed,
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

String _connectionFailureText(ReconnectFailureKind kind) => switch (kind) {
  ReconnectFailureKind.untrusted => S.untrustedHost,
  ReconnectFailureKind.approvalNotGranted => S.approvalNotGranted,
  _ => S.connectionFailed,
};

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

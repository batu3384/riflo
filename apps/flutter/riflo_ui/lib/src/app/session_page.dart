import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../data/device_model.dart';
import '../data/session_bridge.dart';
import '../rust/api.dart';
import '../theme/riflo_theme.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';
import 'session_chrome.dart';
import 'session_controller.dart';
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
  });

  final RifloDevice device;
  final VoidCallback onClose;

  /// Test enjeksiyonu — null ise production MethodChannel bridge'i kurulur.
  final VideoTextureBridge? videoBridge;

  /// Test enjeksiyonu — null ise production FRB session bridge'i kurulur.
  final RifloSessionBridge? sessionBridge;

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
  );

  /// Klavye input'u bu node'a akar — oturum sayfasi acikken yazilan her tus
  /// uzak host'a gider (yazdirilabilirler unicode, kisayollar HID).
  final FocusNode _keyFocus = FocusNode(debugLabel: 'riflo-session-input');

  StreamSubscription<FrameDto>? _frames;
  Timer? _statsTimer;
  int? _textureId;
  int _wireCount = 0;
  int _lastSeq = -1;
  int _seqGaps = 0;
  Rect _fitted = Rect.zero;
  Size _surfaceSize = Size.zero;
  String _status = S.connectingTo;
  bool _failed = false;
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
    unawaited(_connect());
  }

  Future<void> _connect() async {
    setState(() => _status = '${S.connectingTo} ${widget.device.displayName}…');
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
          if (mounted) {
            setState(() {
              _failed = true;
              _status = '${S.connectionFailed}: $error';
            });
          }
        },
      );
      _started = true;
      // slice B katmanlari baglaninca baslar — event stream, pano pollu,
      // fps/bitrate/rtt sayaci. Rust baslatma hatasi input'u kirmasin diye
      // guard'li: session bridge rust'suz testlerde cagrilmaz.
      try {
        _session.start();
      } catch (_) {}
      _statsTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_pollStats()),
      );
      if (mounted) setState(() => _status = S.waitingForVideo);
    } catch (error) {
      if (mounted) {
        setState(() {
          _failed = true;
          _status = '${S.connectionFailed}: $error';
        });
      }
    }
  }

  void _onWireFrame(FrameDto frame) {
    if (_closing) return;
    _wireCount++;
    _session.noteWireFrame(frame.data.length);
    if (_lastSeq >= 0 && frame.seq > _lastSeq + 1) {
      _seqGaps += frame.seq - _lastSeq - 1;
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

  Future<void> _pollStats() async {
    if (!mounted || _closing) return;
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
    // host'ta basili tus/dugme kalmamali — kapanis once release gonderir
    _session.releaseAllInputs();
    await _frames?.cancel();
    _statsTimer?.cancel();
    try {
      await _bridge.shutdown();
    } catch (_) {}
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
                            child: Texture(textureId: _textureId!),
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
                        if (_wireCount > 0) ...[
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
                          RifloButton(
                            label: S.tryAgain,
                            prominent: true,
                            onPressed: () {
                              setState(() {
                                _failed = false;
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
              Positioned(
                top: RifloSpacing.toolbarTopOffset,
                left: 0,
                right: 0,
                child: SessionChrome(
                  controller: _session,
                  deviceName: widget.device.displayName,
                  onDisconnect: _close,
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
                          color: _failed
                              ? RifloColors.danger
                              : RifloColors.warning,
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
            // Decode saglik overlay'i — fps / latency / queue depth native
            // sayaclardan; wire tarafi dart sayaclarindan.
            if (hasVideo)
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
    if (counters.dropped > 0) parts.add('drop=${counters.dropped}');
    if (_seqGaps > 0) parts.add('gap=$_seqGaps');
    return parts.join(' · ');
  }
}

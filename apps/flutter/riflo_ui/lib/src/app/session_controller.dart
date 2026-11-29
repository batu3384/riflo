// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/session_bridge.dart';
import 'chat_panel.dart';
import 'clipboard_sync.dart';
import 'cursor/remote_cursor.dart';
import 'monitor_picker.dart';
import 'session_input.dart';
import 'transfers/file_transfer_controller.dart';
import 'video/video_geometry.dart';

/// Oturumun baglanti fazinin UI aynasi — apple RemoteSession state parity'si.
enum SessionPhase { connecting, connected, reconnecting, failed }

/// Client mikrofon toggle state'i. Engine cagrisi injection'dir; boylece
/// controller widget/unit testlerinde native/rust bagimliligi olmadan dogrulanir.
class SessionMicController extends ChangeNotifier {
  SessionMicController({Future<bool> Function(bool enabled)? setEnabled})
    : _setEnabled = setEnabled;

  final Future<bool> Function(bool enabled)? _setEnabled;

  bool _enabled = false;
  bool _available = true;
  bool _busy = false;

  bool get enabled => _enabled;
  bool get available => _available;
  bool get busy => _busy;

  Future<void> toggle() async {
    if (_busy || !_available) return;
    final setter = _setEnabled;
    if (setter == null) {
      _available = false;
      notifyListeners();
      return;
    }
    _busy = true;
    notifyListeners();
    final target = !_enabled;
    var accepted = false;
    try {
      accepted = await setter(target);
    } catch (_) {
      accepted = false;
    }
    _busy = false;
    if (accepted) {
      _enabled = target;
    } else if (target) {
      // Acma istegi engine tarafindan reddedildiyse en olasi sebep platform
      // destegi/mikrofon yoklugu; buton tekrar tekrar basili kalmasin.
      _available = false;
    }
    notifyListeners();
  }
}

/// Faz 3 slice B orkestratori: input/monitor/chat/pano alt-kontrolorlerini
/// tek yerde toplar, host event stream'ini dagitir, istatistik ve kalite
/// durumunu tasir.
///
/// Anti-bug sozlesmeleri:
/// - Monitor listesi kullanici secimini ezmez (MonitorSelection icinde).
/// - Reconnect'te kalite profili ve kullanici monitor secimi yeniden gonderilir
///   ([resendSessionState]) — host yeni oturumda varsayilanina doner.
/// - Input tik/hareket/tus tek sirali kanaldan akar (controller icinde).
class SessionController extends ChangeNotifier {
  SessionController({
    required RifloSessionBridge bridge,
    required bool hostIsWindows,
    bool isOnlinePath = false,
    bool clipboardEnabled = true,
    bool Function()? clipboardEnabledProvider,
    Future<bool> Function(bool enabled)? microphoneSet,
    Future<String?> Function()? clipboardRead,
    Future<void> Function(String text)? clipboardWrite,
    Duration statsInterval = const Duration(seconds: 1),
  }) : _bridge = bridge,
       _isOnlinePath = isOnlinePath,
       input = SessionInputController(send: bridge.sendInput),
       viewport = VideoViewportController(),
       monitors = MonitorSelection(
         isWindowsHost: hostIsWindows,
         send: bridge.selectMonitor,
       ),
       chat = ChatController(send: bridge.sendChat),
       transfers = FileTransferController(bridge: bridge),
       microphone = SessionMicController(setEnabled: microphoneSet),
       cursor = RemoteCursorController(),
       clipboard = ClipboardSyncController(
         send: bridge.sendClipboardText,
         readLocal: clipboardRead,
         writeLocal: clipboardWrite,
       ) {
    // Input mapping her pointer event'te viewport'un guncel immutable
    // transform'unu okur; boylece zoom/pan/mode degisimi render'dan ayrilmaz.
    input.viewport = viewport;
    _clipboardEnabled = clipboardEnabled;
    _clipboardEnabledProvider = clipboardEnabledProvider;
    _statsInterval = statsInterval;
  }

  final RifloSessionBridge _bridge;
  final bool _isOnlinePath;
  late final bool _clipboardEnabled;
  bool Function()? _clipboardEnabledProvider;
  late final Duration _statsInterval;

  bool get _clipboardActive =>
      _clipboardEnabledProvider?.call() ?? _clipboardEnabled;

  void _syncClipboardGate() {
    if (_clipboardActive) {
      clipboard.start();
    } else {
      clipboard.stop();
    }
  }

  final SessionInputController input;
  final VideoViewportController viewport;
  final MonitorSelection monitors;
  final ChatController chat;
  final FileTransferController transfers;
  final SessionMicController microphone;
  final RemoteCursorController cursor;
  final ClipboardSyncController clipboard;

  StreamSubscription<SessionEvent>? _events;
  Timer? _statsTimer;

  SessionPhase _phase = SessionPhase.connecting;
  int _reconnectAttempt = 0;
  int _quality = 1; // Dengeli — apple parity default
  int _fps = 0;
  int _bitrateBps = 0;
  double _rttMs = -1;
  int _framesInWindow = 0;
  int _bytesInWindow = 0;
  bool _started = false;

  SessionPhase get phase => _phase;
  int get reconnectAttempt => _reconnectAttempt;
  int get quality => _quality;
  int get fps => _fps;
  int get bitrateBps => _bitrateBps;
  double get rttMs => _rttMs;
  bool get isOnlinePath => _isOnlinePath;

  /// Session baglandi — event dinleme + pano pollu + istatistik baslar.
  /// Reconnect'te de cagrilir: stream zaten dinleniyorsa tekrar baglanmaz.
  void start() {
    if (!_started) {
      _started = true;
      _events = _bridge.watchEvents().listen(_dispatch);
      _syncClipboardGate();
      _statsTimer = Timer.periodic(_statsInterval, (_) => unawaited(_tick()));
    }
    _phase = SessionPhase.connected;
    _reconnectAttempt = 0;
    notifyListeners();
  }

  void markConnecting() {
    _phase = SessionPhase.connecting;
    _reconnectAttempt = 0;
    notifyListeners();
  }

  void markReconnecting(int attempt) {
    _phase = SessionPhase.reconnecting;
    _reconnectAttempt = attempt;
    notifyListeners();
  }

  void markFailed() {
    _phase = SessionPhase.failed;
    notifyListeners();
  }

  /// Reconnect sonrasi host varsayilanlara doner: kalite + kullanici monitor
  /// secimi yeniden gonderilir (apple didConnect parity'si).
  Future<void> resendSessionState() async {
    try {
      await _bridge.setQuality(_quality);
    } catch (_) {}
    await monitors.resendUserSelection();
  }

  void _dispatch(SessionEvent event) {
    switch (event) {
      case MonitorListEvent(:final monitors):
        this.monitors.applyMonitorList(monitors);
      case ChatReceivedEvent(:final text):
        chat.receive(text);
      case ClipboardTextEvent(:final text):
        if (_clipboardActive) unawaited(clipboard.applyRemoteText(text));
      case ClipboardPngEvent():
        // v1 kapsam disi — bilgi amacli
        break;
      case FileOfferEvent() || FileProgressEvent():
        transfers.handleEvent(event);
      case CursorPositionEvent() || CursorShapeEvent() || CursorBitmapEvent():
        cursor.handle(event);
    }
  }

  /// Video pipeline'dan wire kare bildirimi — fps/bitrate penceresine ekler.
  void noteWireFrame(int byteCount) {
    _framesInWindow += 1;
    _bytesInWindow += byteCount;
  }

  Future<void> _tick() async {
    // Ayar oturum sırasında değişirse bir sonraki stats tick'inde (<=1sn)
    // iki yön de güncellenir: poll durur/başlar, uzak apply gate'i anlık okunur.
    _syncClipboardGate();
    final intervalSeconds = _statsInterval.inMilliseconds / 1000.0;
    _fps = (_framesInWindow / intervalSeconds).round();
    _bitrateBps = (_bytesInWindow * 8 / intervalSeconds).round();
    _framesInWindow = 0;
    _bytesInWindow = 0;
    try {
      final rtt = await _bridge.measureRttMs();
      if (rtt >= 0) _rttMs = rtt;
    } catch (_) {
      // baglanti koptuyse metrik dondurulemez — session phase yuzeyler
    }
    notifyListeners();
  }

  /// Kalite secimi — hemen host'a gonderilir; reconnect'te tekrarlanir.
  void setQuality(int profile) {
    if (profile == _quality) return;
    _quality = profile;
    notifyListeners();
    unawaited(
      _bridge.setQuality(profile).catchError((_) {
        // kalite mesaji kontrol kanalinda fire-and-forget; kayip halinde
        // reconnect restore tekrar gonderir
      }),
    );
  }

  /// Oturum kapanisi/fokus kaybi — basili tus ve dugmeler birakilir.
  void releaseAllInputs() => input.releaseAll();

  @override
  void dispose() {
    _events?.cancel();
    _statsTimer?.cancel();
    clipboard.stop();
    transfers.dispose();
    viewport.dispose();
    microphone.dispose();
    cursor.dispose();
    monitors.dispose();
    chat.dispose();
    super.dispose();
  }
}

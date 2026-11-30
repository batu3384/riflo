// ignore_for_file: prefer_initializing_formals — cross-library constructor injection; private named param cagiran tarafta erisilemez.
import 'dart:async';

/// Baglanti kopmasi sinifi. auth/superseded retry edilmez; digerleri
/// gecici network varsayilir.
enum ReconnectFailureKind { network, untrusted, approvalNotGranted, superseded }

ReconnectFailureKind classifyReconnectError(String errorText) {
  final text = errorText.toLowerCase();
  if (text.contains('host approval not granted')) {
    return ReconnectFailureKind.approvalNotGranted;
  }
  if (text.contains('untrusted') ||
      text.contains('auth_failure') ||
      text.contains('not trusted')) {
    return ReconnectFailureKind.untrusted;
  }
  if (text.contains('superseded')) return ReconnectFailureKind.superseded;
  return ReconnectFailureKind.network;
}

/// webui/macOS parity reconnect state machine'i:
/// - 1/2/4/8 sn backoff, en fazla 4 deneme
/// - single-flight: bir connect denemesi ucar ken yeni zincir baslamaz
/// - kullanici kapattiysa watchdog/reconnect asla tetiklenmez
///
/// Zamanlama ve connect isi disaridan enjekte edilir — widget testleri gercek
/// sure beklemeden deterministik calisir.
class ReconnectController {
  ReconnectController({
    required Future<bool> Function() attemptConnect,
    Future<void> Function(Duration delay)? sleeper,
    void Function(int attempt)? onAttempt,
    void Function()? onConnected,
    void Function(ReconnectFailureKind kind)? onFailed,
    void Function(String error)? classifyErrorText,
  }) : _attemptConnect = attemptConnect,
       _sleeper = sleeper ?? _defaultSleep,
       _onAttempt = onAttempt,
       _onConnected = onConnected,
       _onFailed = onFailed,
       _classifyErrorText = classifyErrorText;

  static const int maxAttempts = 4;
  static const List<Duration> backoff = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];

  final Future<bool> Function() _attemptConnect;
  final Future<void> Function(Duration delay) _sleeper;
  final void Function(int attempt)? _onAttempt;
  final void Function()? _onConnected;
  final void Function(ReconnectFailureKind kind)? _onFailed;
  final void Function(String error)? _classifyErrorText;

  int _attempt = 0;
  int _generation = 0;
  bool _active = false;
  bool _inFlight = false;
  bool _userDisconnected = false;
  bool _terminal = false;

  int get attempt => _attempt;
  bool get active => _active;
  bool get inFlight => _inFlight;
  bool get userDisconnected => _userDisconnected;
  bool get terminal => _terminal;

  static Future<void> _defaultSleep(Duration delay) =>
      Future<void>.delayed(delay);

  bool _isCurrent(int generation) =>
      generation == _generation && _active && !_userDisconnected && !_terminal;

  /// Baglanti koptugu tespit edilince cagrilir. Zaten reconnect zinciri
  /// aktifse veya connect denemesi ucar ken no-op — webui'de kanitlanan
  /// paralel 1/4->2/4->1/4 zincir bug'inin yapisal karsisidir.
  void connectionDropped() {
    if (_userDisconnected || _terminal || _active || _inFlight) return;
    _active = true;
    _attempt = 0;
    final generation = ++_generation;
    unawaited(_run(generation));
  }

  Future<void> _run(int generation) async {
    while (_isCurrent(generation) && _attempt < maxAttempts) {
      await _sleeper(backoff[_attempt]);
      if (!_isCurrent(generation)) return;
      _attempt++;
      _inFlight = true;
      _onAttempt?.call(_attempt);
      bool connected = false;
      try {
        connected = await _attemptConnect();
      } catch (_) {
        connected = false;
      } finally {
        if (generation == _generation) _inFlight = false;
      }
      if (!_isCurrent(generation)) return;
      if (connected) {
        _active = false;
        _attempt = 0;
        _onConnected?.call();
        return;
      }
    }
    if (_isCurrent(generation)) {
      _active = false;
      _terminal = true;
      _onFailed?.call(ReconnectFailureKind.network);
    }
  }

  /// Rust tarafinda connect bootstrap hatasi auth/superseded sinifindaysa
  /// zinciri bekletmeden bitirir. Error text'i rust bridge'den pollanir —
  /// FRB stream API bootstrap hatasini normal stream error olarak tasimiyor.
  void failFastIfTerminal(String errorText) {
    if (errorText.isEmpty || _terminal) return;
    _classifyErrorText?.call(errorText);
    final kind = classifyReconnectError(errorText);
    if (kind != ReconnectFailureKind.network && _active) {
      _active = false;
      _terminal = true;
      _inFlight = false;
      _generation++;
      _onFailed?.call(kind);
    }
  }

  /// Kullanici disconnect'i — tum timer zincirlerini oldurur ve sonraki drop
  /// bildirimlerini yoksayar. Generation artisi, iptal edilmeden once baslamis
  /// async denemenin gec completion'inin zinciri diriltmesini de engeller.
  void cancel({required bool userInitiated}) {
    if (userInitiated) _userDisconnected = true;
    _active = false;
    _generation++;
  }

  /// Manual reconnect/onConnected sonrasi watchdog'un tekrar devreye
  /// girebilmesi icin terminal kullanici bayragi disinda durum temizlenir.
  void reset() {
    _active = false;
    _attempt = 0;
    _inFlight = false;
    _userDisconnected = false;
    _terminal = false;
    _generation++;
  }
}

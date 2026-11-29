import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Basit kanal invoker tipi — testler platform channel olmadan state
/// makinesini dogrulayabilsin diye production MethodChannel ince sarılır.
typedef WindowMethodInvoker = Future<Object?> Function(String method);

/// Windows runner'in borderless fullscreen implementasyonu var mi?
bool defaultFullscreenSupported() {
  return !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
}

/// Oturum icin yerel fullscreen kisayolu mu?
///
/// F11 bilincli olarak modifier'dan bagimsiz yakalanir: uzak tarafa F11
/// gondermek isteyen kullanici icin protokolde ayri bir "remote key" UI'i
/// yoktur; kisayol sozlesmesi masaustu remote-desktop urunleriyle aynidir.
/// Ctrl+Alt+Enter hem ana Enter hem numpad Enter'i kapsar. Escape ozellikle
/// burada YOK — Escape uzak oturuma aittir.
bool isFullscreenShortcut(
  LogicalKeyboardKey key, {
  required bool controlPressed,
  required bool altPressed,
}) {
  if (key == LogicalKeyboardKey.f11) return true;
  final isEnter =
      key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
  return isEnter && controlPressed && altPressed;
}

/// `riflo/window` fullscreen durum kontroloru.
///
/// Kanal method-call handler'i WindowsCaptionController'a aittir; bu controller
/// handler'i ezmez. Fullscreen transition'lari yalnizca bu API uzerinden
/// baslatildigi icin method sonuclari authoritative state tasir; acilista da
/// `getFullscreenState` ile native taraf sorgulanir.
class WindowFullscreenController extends ChangeNotifier {
  WindowFullscreenController({bool? supported, WindowMethodInvoker? invoker})
    : _supportedOverride = supported,
      // ignore: prefer_initializing_formals — public named parameter, private alan
      _invoker = invoker;

  static const MethodChannel channel = MethodChannel('riflo/window');

  final bool? _supportedOverride;
  final WindowMethodInvoker? _invoker;

  bool _isFullscreen = false;
  bool _busy = false;
  bool _disposed = false;
  Future<void>? _startQuery;

  bool get isSupported => _supportedOverride ?? defaultFullscreenSupported();
  bool get isFullscreen => _isFullscreen;
  bool get busy => _busy;

  Future<void> start() {
    if (!isSupported || _disposed) return Future<void>.value();
    // Ayni future paylasilir: ilk kullanici F11'ine native query henuz
    // donerken basilirsa transition query'nin uzerine degil ardina biner.
    return _startQuery ??= _queryInitialState();
  }

  Future<void> _queryInitialState() async {
    try {
      final result = await _invoke('getFullscreenState');
      final parsed = fullscreenStateFromResult(result);
      if (parsed != null) _apply(parsed);
    } catch (error) {
      debugPrint('window fullscreen state query failed: $error');
    }
  }

  Future<bool> enterFullscreen() => _setFullscreen(true);
  Future<bool> exitFullscreen() => _setFullscreen(false);
  Future<bool> toggleFullscreen() => _setFullscreen(!_isFullscreen);

  Future<bool> _setFullscreen(bool target) async {
    if (!isSupported || _disposed) return _isFullscreen;
    final initialQuery = _startQuery;
    if (initialQuery != null) await initialQuery;
    if (_busy || _disposed) return _isFullscreen;
    _busy = true;
    var next = _isFullscreen;
    try {
      final result = await _invoke(
        target ? 'enterFullscreen' : 'exitFullscreen',
      );
      next = fullscreenStateFromResult(result) ?? target;
      _apply(next);
    } catch (error) {
      debugPrint('window fullscreen transition failed: $error');
    } finally {
      _busy = false;
    }
    return next;
  }

  Future<Object?> _invoke(String method) {
    final invoker = _invoker;
    if (invoker != null) return invoker(method);
    return channel.invokeMethod<dynamic>(method);
  }

  void _apply(bool value) {
    if (_disposed || value == _isFullscreen) return;
    _isFullscreen = value;
    notifyListeners();
  }

  /// Native channel cevabindan fullscreen bitini cozer. Runner map dondurur;
  /// boolean kabul test/ilerideki sade native implementasyon toleransidir.
  static bool? fullscreenStateFromResult(Object? result) {
    if (result is bool) return result;
    if (result is Map) {
      final value = result['fullscreen'];
      if (value is bool) return value;
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

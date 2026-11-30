import 'dart:async';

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
/// Pencere durumu herhangi bir session widget'indan uzun omurludur; bu
/// yuzden production'da [shared] instance kullanilir. Session-page bazli
/// instance'lar reconnect churn'unda dispose/exit yarışı yaratıyordu:
/// dispose() icindeki unawaited exit, `_disposed` bayragi await sonrasi
/// erken-return'a yol actigi icin native'e hic ulasmiyordu ve kullanici
/// F11 yakalayicisi olmayan borderless fullscreen'de kalabiliyordu.
///
/// Transition'lar serialize edilir: her istek zincire biner, target
/// execution aninda cozulur (toggle icin kritik — cagri anindaki bayat
/// state yerine zincirin o noktasindaki gercek state kullanilir). Hicbir
/// kullanici niyeti sessizce dusurulmez; busy-drop yoktur. Zaten hedef
/// state'teysek native round-trip atlanir.
class WindowFullscreenController extends ChangeNotifier {
  WindowFullscreenController({bool? supported, WindowMethodInvoker? invoker})
    : _supportedOverride = supported,
      // ignore: prefer_initializing_formals — public named parameter, private alan
      _invoker = invoker;

  static const MethodChannel channel = MethodChannel('riflo/window');

  /// Production instance'i — pencere omru boyunca tek. Testler kendi
  /// instance'larini invoker override ile kurar; bu alana dokunmaz.
  static final WindowFullscreenController shared = WindowFullscreenController();

  final bool? _supportedOverride;
  final WindowMethodInvoker? _invoker;

  bool _isFullscreen = false;
  bool _disposed = false;
  Future<void>? _startQuery;
  Future<void> _transitionChain = Future<void>.value();

  bool get isSupported => _supportedOverride ?? defaultFullscreenSupported();
  bool get isFullscreen => _isFullscreen;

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

  Future<bool> enterFullscreen() => _scheduleTransition(() => true);
  Future<bool> exitFullscreen() => _scheduleTransition(() => false);

  /// Toggle target'i execution aninda cozulur — zincirde oncesinde baska
  /// transition varsa onun sonucu baz alinir, cagri anindaki bayat state
  /// degil. Ard arda hizli F11'ler enter+exit cifti olarak dogru sirayla
  /// isler.
  Future<bool> toggleFullscreen() => _scheduleTransition(() => !_isFullscreen);

  /// Her transition zincire biner ve sirayla calisir. Zincir hicbir zaman
  /// hata ile kirilmaz; tek transition'in failure'i sonrakileri engellemez.
  Future<bool> _scheduleTransition(bool Function() resolveTarget) {
    final completer = Completer<bool>();
    _transitionChain = _transitionChain.then((_) async {
      try {
        completer.complete(await _runTransition(resolveTarget));
      } catch (error) {
        debugPrint('window fullscreen transition scheduling failed: $error');
        completer.complete(_isFullscreen);
      }
    });
    return completer.future;
  }

  Future<bool> _runTransition(bool Function() resolveTarget) async {
    if (!isSupported || _disposed) return _isFullscreen;
    final initialQuery = _startQuery;
    if (initialQuery != null) await initialQuery;
    if (_disposed) return _isFullscreen;
    final target = resolveTarget();
    if (target == _isFullscreen) {
      // Zaten hedef state'teyiz — native round-trip israf; ustelik native
      // taraf da ayni sekilde no-op donerdi.
      return _isFullscreen;
    }
    try {
      final result = await _invoke(
        target ? 'enterFullscreen' : 'exitFullscreen',
      );
      final next = fullscreenStateFromResult(result) ?? target;
      _apply(next);
      return next;
    } catch (error) {
      debugPrint('window fullscreen transition failed: $error');
      return _isFullscreen;
    }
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


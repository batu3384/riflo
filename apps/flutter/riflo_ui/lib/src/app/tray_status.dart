// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../data/device_directory.dart';
import 'riflo_l10n.dart';
import 'riflo_strings.dart';

/// Windows tray baglam menusundeki gri durum satirini besler — native
/// sozlesme `windows/runner/flutter_window.cpp` icindeki `riflo/shell`
/// kanali: `setTrayStatus` + `{"text": string}`. Native taraf metni
/// yorumlamaz; l10n ve oturum sayisi tamamen burada cozulur.
///
/// Durum metni semantigi macOS `HostService.statusText` parity'sidir:
///   sharing kapali              -> remoteAccessOff
///   1 aktif oturum              -> trayOneDeviceControlling (tekil cümle)
///   N aktif oturum              -> devicesConnected(N)
///   sharing acik, oturum yok    -> readyForConnections
/// (macOS'taki "izin bekleniyor" dali Windows'ta izin gating'i olmadigi icin
/// bilincli yok.)
///
/// Tetikleyiciler: directory notify (sharing toggle + session_started/ended
/// host event'leri uzerinden) ve RifloL10n dil degisimi. Tekrarlari bastirmak
/// icin son gonderilen metinle dedupe edilir. Windows disinda tamamen no-op;
/// kanal hatalari yutulur — tray push'u hicbir akisi kirmamali.
class TrayStatusPusher {
  TrayStatusPusher({
    required RifloDirectory directory,
    MethodChannel? channel,
    bool? enabled,
  }) : _directory = directory,
       _channel = channel ?? const MethodChannel('riflo/shell'),
       _enabled = enabled ?? Platform.isWindows;

  final RifloDirectory _directory;
  final MethodChannel _channel;
  final bool _enabled;

  String? _lastPushed;
  bool _started = false;

  /// Paylasim/oturum durumundan aktif dilde tray metni — pure fonksiyon,
  /// birim testleri bunu dogrular.
  static String statusText({
    required bool sharingEnabled,
    required int activeSessions,
  }) {
    if (!sharingEnabled) return S.remoteAccessOff;
    if (activeSessions == 1) return S.trayOneDeviceControlling;
    if (activeSessions > 1) return S.devicesConnected(activeSessions);
    return S.readyForConnections;
  }

  void start() {
    if (_started || !_enabled) return;
    _started = true;
    _directory.addListener(_push);
    RifloL10n.instance.addListener(_push);
    _push();
  }

  void dispose() {
    if (!_started) return;
    _started = false;
    _directory.removeListener(_push);
    RifloL10n.instance.removeListener(_push);
  }

  void _push() {
    final text = statusText(
      sharingEnabled: _directory.localInfo.sharingEnabled,
      activeSessions: _directory.localInfo.activeSessions,
    );
    if (text == _lastPushed) return;
    _lastPushed = text;
    unawaited(
      _channel.invokeMethod<dynamic>('setTrayStatus', {'text': text}).catchError(
        (_) {
          // Native tray yoksa (plugin henuz kurulmadi/cikis aninda) sessizce
          // duser — bir sonraki state degisiminde tekrar denenir. Dedupe
          // bilincli olarak onceden yapildi: basarisiz push tekrar denenmez,
          // tray durumu gecici olarak stale kalabilir (kabul edilen trade-off,
          // kritik yol degil).
        },
      ),
    );
  }
}

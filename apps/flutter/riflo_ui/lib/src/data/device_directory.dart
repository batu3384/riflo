import 'dart:async';

import 'package:flutter/foundation.dart';

import 'device_model.dart';
import 'riflo_backend.dart';

enum DirectoryStatus { starting, ready, failed }

/// macOS DeviceDirectory semantiginin Flutter karsiligi: mDNS online kayitlari
/// + kalici trust kayitlari tek cihaz listesinde birlesir.
class RifloDirectory extends ChangeNotifier {
  RifloDirectory({required this.backend, required this.deviceName});

  final RifloBackend backend;
  final String deviceName;

  DirectoryStatus status = DirectoryStatus.starting;
  String failureMessage = '';
  String localPeerId = '';
  LocalDeviceInfo localInfo = LocalDeviceInfo.empty;
  List<RifloDevice> devices = const [];

  final Map<String, DiscoveryEvent> _online = {};
  final Map<String, TrustedPeerInfo> _trusted = {};
  final Map<String, String> _platformMeta = {};
  final Map<String, bool> _wakeCache = {};
  bool _started = false;
  StreamSubscription<DiscoveryEvent>? _discoverySub;
  StreamSubscription<HostEvent>? _hostSub;

  List<RifloDevice> get pairedDevices =>
      devices.where((device) => device.isPaired).toList(growable: false);
  List<RifloDevice> get nearbyDevices =>
      devices.where((device) => !device.isPaired).toList(growable: false);

  RifloDevice? deviceById(String id) {
    for (final device in devices) {
      if (device.id == id) return device;
    }
    return null;
  }

  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      localInfo = await backend.initialize(deviceName);
      localPeerId = localInfo.peerId;
      status = DirectoryStatus.ready;
      await refreshTrusted(notify: false);
      _rebuild();
      _discoverySub = backend.watchDevices().listen(
        _handleDiscovery,
        onError: (_) {},
      );
      _hostSub = backend.watchHostEvents().listen((event) async {
        await refreshTrusted();
        await refreshLocalInfo();
      }, onError: (_) {});
    } catch (error) {
      status = DirectoryStatus.failed;
      failureMessage = '$error';
    }
    notifyListeners();
  }

  void _handleDiscovery(DiscoveryEvent event) {
    if (event.peerId == localPeerId) return;
    if (event.isFound) {
      _online[event.peerId] = event;
      if (event.platformText.isNotEmpty) {
        _platformMeta[event.peerId] = event.platformText;
      }
      if (event.macHex.isNotEmpty) _wakeCache[event.peerId] = true;
    } else {
      _online.remove(event.peerId);
    }
    _rebuild();
    notifyListeners();
  }

  Future<void> refreshTrusted({bool notify = true}) async {
    final peers = await backend.trustedPeers();
    _trusted
      ..clear()
      ..addEntries(
        peers
            .where((peer) => !peer.revoked)
            .map((peer) => MapEntry(peer.id, peer)),
      );
    // Offline trusted cihazlar icin Wake gorunurlugu kalici rust cache'inden
    // gelir. Paralel sorgu: discovery olmadan restart sonrasi da dogru durum.
    await Future.wait([
      for (final peer in peers.where((peer) => !peer.revoked))
        backend
            .canWakeDevice(peer.id)
            .then((value) {
              if (value) _wakeCache[peer.id] = true;
            })
            .catchError((_) {}),
    ]);
    _rebuild();
    if (notify) notifyListeners();
  }

  /// Wake-on-LAN paketi gonderir. Basari yalnizca "paket gonderildi" demektir;
  /// cihazin uyandigi sonraki discovery ile dogrulanir.
  Future<void> wake(RifloDevice device) => backend.wakeDevice(device.id);

  Future<void> refreshLocalInfo() async {
    localInfo = await backend.localInfo();
    localPeerId = localInfo.peerId;
    _rebuild();
    notifyListeners();
  }

  void _rebuild() {
    final result = <String, RifloDevice>{};
    for (final peer in _trusted.values) {
      if (peer.id == localPeerId) continue;
      result[peer.id] = RifloDevice(
        id: peer.id,
        name: peer.name,
        platform: parseDevicePlatform(_platformMeta[peer.id], peer.name),
        isPaired: true,
        pairedAtUnix: peer.pairedAtUnix,
        lastUsedUnix: peer.lastUsedUnix,
        canWake: _wakeCache[peer.id] ?? false,
      );
    }
    for (final entry in _online.entries) {
      if (entry.key == localPeerId) continue;
      final found = entry.value;
      final existing = result[entry.key];
      final name = found.name.isNotEmpty ? found.name : (existing?.name ?? '');
      final platform = parseDevicePlatform(
        found.platformText.isNotEmpty
            ? found.platformText
            : _platformMeta[entry.key],
        name,
      );
      result[entry.key] = RifloDevice(
        id: entry.key,
        name: name,
        platform: platform,
        addresses: found.addresses,
        isPaired: existing?.isPaired ?? false,
        pairedAtUnix: existing?.pairedAtUnix ?? 0,
        lastUsedUnix: existing?.lastUsedUnix ?? 0,
        canWake: found.macHex.isNotEmpty || (existing?.canWake ?? false),
      );
    }
    // Apple parity: iPhone/iPad kontrol edilemez; listeden filtrelenir.
    final visible = result.values
        .where(
          (device) =>
              device.platform != DevicePlatform.iphone &&
              device.platform != DevicePlatform.ipad,
        )
        .toList();
    visible.sort((lhs, rhs) {
      if (lhs.isPaired != rhs.isPaired) return lhs.isPaired ? -1 : 1;
      if (lhs.isOnline != rhs.isOnline) return lhs.isOnline ? -1 : 1;
      if (lhs.lastUsedUnix != rhs.lastUsedUnix) {
        return rhs.lastUsedUnix.compareTo(lhs.lastUsedUnix);
      }
      return lhs.displayName.toLowerCase().compareTo(
        rhs.displayName.toLowerCase(),
      );
    });
    devices = List.unmodifiable(visible);
  }

  Future<void> pair(RifloDevice device, String pin) async {
    await backend.pair(device, pin);
    await refreshTrusted(notify: false);
    await refreshLocalInfo();
  }

  Future<void> pairRemote(String peerId, String pin) async {
    await backend.pairRemote(peerId, pin);
    await refreshTrusted(notify: false);
    await refreshLocalInfo();
  }

  Future<void> forget(RifloDevice device) async {
    await backend.forget(device.id);
    await refreshTrusted(notify: false);
    await refreshLocalInfo();
  }

  Future<void> setSharingEnabled(bool enabled) async {
    await backend.setSharingEnabled(enabled);
    await refreshLocalInfo();
  }

  Future<String> beginPairing() async {
    final pin = await backend.beginPairing();
    await refreshLocalInfo();
    return pin;
  }

  Future<void> endPairing() async {
    await backend.endPairing();
    await refreshLocalInfo();
  }

  Future<String> pairingStatus() => backend.pairingStatus();
  Future<String> pairingQrPayload() => backend.pairingQrPayload();

  @override
  void dispose() {
    unawaited(_discoverySub?.cancel() ?? Future<void>.value());
    unawaited(_hostSub?.cancel() ?? Future<void>.value());
    super.dispose();
  }
}

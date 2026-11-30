import 'dart:async';

import 'package:flutter/foundation.dart';

import 'chat_store.dart';
import 'device_model.dart';
import 'riflo_backend.dart';

enum DirectoryStatus { starting, ready, failed }

enum DiscoveryStatus { starting, browsing, unavailable }

/// macOS DeviceDirectory semantiginin Flutter karsiligi: mDNS online kayitlari
/// + kalici trust kayitlari tek cihaz listesinde birlesir.
class RifloDirectory extends ChangeNotifier {
  RifloDirectory({required this.backend, required this.deviceName}) {
    // Sidebar rozeti ve Bu Mac karti hostChat degisiminde de tazelenmeli —
    // directory dinleyicileri tek animasyon kaynagi olarak kullanir.
    hostChat.addListener(notifyListeners);
  }

  final RifloBackend backend;
  final String deviceName;

  /// Host tarafi sohbet store'u — apple HostService.ChatStore parity'si:
  /// uzak client mesajlari kind="chat" host event'iyle duser, gonderim tum
  /// aktif istemci oturumlarina fan-out edilir, son oturum kapaninca reset.
  late final ChatController hostChat = ChatController(
    send: backend.hostSendChat,
  );

  DirectoryStatus status = DirectoryStatus.starting;
  DiscoveryStatus discoveryStatus = DiscoveryStatus.starting;
  String failureMessage = '';
  String localPeerId = '';
  LocalDeviceInfo localInfo = LocalDeviceInfo.empty;
  List<RifloDevice> devices = const [];
  HostSettingsInfo hostSettings = HostSettingsInfo.empty;
  final List<HostApprovalRequest> approvalRequests = [];
  final Map<int, Timer> _approvalExpiry = {};

  final Map<String, DiscoveryEvent> _online = {};
  final Map<String, TrustedPeerInfo> _trusted = {};
  final Map<String, String> _platformMeta = {};
  final Map<String, bool> _wakeCache = {};
  final Set<String> activeClientSessionIds = <String>{};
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
      await refreshHostSettings(notify: false);
      _rebuild();
      _discoverySub = backend.watchDevices().listen(
        _handleDiscovery,
        onError: (_) => _discoveryUnavailable(),
        onDone: _discoveryUnavailable,
        cancelOnError: true,
      );
      _hostSub = backend.watchHostEvents().listen((event) async {
        // kind="chat": trust/localinfo tazelemesi gerektirmez — mesaj dogrudan
        // host sohbet store'una duser (apple receiveChat parity'si).
        if (event.kind == 'chat') {
          if (event.text.isNotEmpty) hostChat.receive(event.text);
          return;
        }
        if (event.kind == 'approval_request') {
          _addApprovalRequest(event);
          return;
        }
        if (event.kind == 'approval_closed') {
          approvalRequests.removeWhere((item) => item.id == event.approvalId);
          _approvalExpiry.remove(event.approvalId)?.cancel();
          notifyListeners();
          return;
        }
        await refreshTrusted();
        await refreshLocalInfo();
        // apple HostController parity'si: sohbet gecmisi oturum kapsamlidir —
        // son istemci oturumu kapandiginda store reset'lenir.
        if (event.kind == 'session_ended' && localInfo.activeSessions == 0) {
          hostChat.reset();
        }
      }, onError: (_) {});
    } catch (error) {
      status = DirectoryStatus.failed;
      failureMessage = '$error';
    }
    notifyListeners();
  }

  void _handleDiscovery(DiscoveryEvent event) {
    if (event.browserReady) {
      discoveryStatus = DiscoveryStatus.browsing;
      notifyListeners();
      return;
    }
    if (event.peerId == localPeerId) return;
    discoveryStatus = DiscoveryStatus.browsing;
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

  void _discoveryUnavailable() {
    discoveryStatus = DiscoveryStatus.unavailable;
    _online.clear();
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

  /// Client tarafi oturum canliligi — DeviceCard "Etkin" chip'inin tek
  /// kaynagi (apple `directory.sessions[device.id]?.isAlive` karsiligi).
  void setClientSessionActive(String deviceId, bool active) {
    final changed = active
        ? activeClientSessionIds.add(deviceId)
        : activeClientSessionIds.remove(deviceId);
    if (changed) notifyListeners();
  }

  Future<void> terminateAllHostConnections() =>
      backend.terminateAllHostSessions();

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

  void _addApprovalRequest(HostEvent event) {
    if (approvalRequests.any((request) => request.id == event.approvalId)) {
      return;
    }
    final request = HostApprovalRequest(
      id: event.approvalId,
      peerId: event.peerId,
      name: event.name,
    );
    approvalRequests.add(request);
    // Rust tarafi 30sn sonra reddeder; UI'daki stale istek de ayni takvimde
    // dusurulur. Gec cevap resolve'da false doner ve sessiz kabul olmaz.
    _approvalExpiry[request.id] = Timer(const Duration(seconds: 30), () {
      approvalRequests.removeWhere((item) => item.id == request.id);
      _approvalExpiry.remove(request.id);
      notifyListeners();
    });
    notifyListeners();
  }

  HostApprovalRequest? get pendingApproval =>
      approvalRequests.isEmpty ? null : approvalRequests.first;

  Future<void> resolveApproval(
    HostApprovalRequest request,
    bool approved,
  ) async {
    await backend.resolveHostApproval(request.id, approved);
    approvalRequests.removeWhere((item) => item.id == request.id);
    _approvalExpiry.remove(request.id)?.cancel();
    notifyListeners();
  }

  Future<void> refreshHostSettings({bool notify = true}) async {
    hostSettings = await backend.hostSettings();
    if (notify) notifyListeners();
  }

  Future<void> _updateHostSetting(
    Future<void> Function(bool enabled) update,
    bool enabled,
  ) async {
    await update(enabled);
    await refreshHostSettings(notify: false);
    await refreshLocalInfo();
  }

  Future<void> setClipboardSync(bool enabled) =>
      _updateHostSetting(backend.setClipboardSync, enabled);
  Future<void> setLanOnly(bool enabled) =>
      _updateHostSetting(backend.setLanOnly, enabled);
  Future<void> setRequireApproval(bool enabled) =>
      _updateHostSetting(backend.setRequireApproval, enabled);
  Future<void> setPrivacyShield(bool enabled) =>
      _updateHostSetting(backend.setPrivacyShield, enabled);
  Future<void> setKeepAwake(bool enabled) =>
      _updateHostSetting(backend.setKeepAwake, enabled);
  Future<void> setStartAtBoot(bool enabled) =>
      _updateHostSetting(backend.setStartAtBoot, enabled);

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

  bool allowsWithoutApproval(String peerId) =>
      _trusted[peerId]?.allowsWithoutApproval ?? false;

  List<RifloDevice> get hostClients => [
    for (final peer in _trusted.values)
      if (peer.id != localPeerId)
        RifloDevice(
          id: peer.id,
          name: peer.name,
          platform: parseDevicePlatform(_platformMeta[peer.id], peer.name),
          addresses: _online[peer.id]?.addresses ?? const [],
          isPaired: true,
        ),
  ]..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));

  Future<void> setPeerUnattended(String peerId, bool enabled) async {
    try {
      await backend.setPeerUnattended(peerId, enabled);
    } finally {
      await refreshTrusted();
    }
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
    for (final timer in _approvalExpiry.values) {
      timer.cancel();
    }
    hostChat.dispose();
    super.dispose();
  }
}

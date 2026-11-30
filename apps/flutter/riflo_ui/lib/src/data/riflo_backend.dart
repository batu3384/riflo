import '../rust/api.dart' as frb;
import 'device_model.dart';

/// UI'nin ihtiyac duydugu cekirdek sinifi. Widget testleri gercek QUIC/mDNS
/// olmadan sahte implementasyonla calisir; production FRB implementasyonudur.
abstract interface class RifloBackend {
  Future<LocalDeviceInfo> initialize(String deviceName);
  Stream<DiscoveryEvent> watchDevices();
  Stream<HostEvent> watchHostEvents();
  Future<LocalDeviceInfo> localInfo();
  Future<List<TrustedPeerInfo>> trustedPeers();
  Future<void> pair(RifloDevice device, String pin);
  Future<void> pairRemote(String peerId, String pin);
  Future<void> forget(String peerId);
  Future<void> setPeerUnattended(String peerId, bool enabled);
  Future<void> setSharingEnabled(bool enabled);
  Future<String> beginPairing();
  Future<void> endPairing();
  Future<String> pairingStatus();
  Future<String> pairingQrPayload();

  // FAZ4-d: Wake-on-LAN. canWake cache'e baglidir; wake yalnizca paketin
  // gonderildigini bildirir (SECURITY.md §12 — cihazin uyandigi garanti edilemez).
  Future<bool> canWakeDevice(String peerId);
  Future<void> wakeDevice(String peerId);

  /// Host tarafindan tum aktif istemci oturumlarina sohbet fan-out'u —
  /// apple HostService chat.send parity'si. Aktif oturum yoksa hata doner;
  /// UI mesaji failed isaretler.
  Future<void> hostSendChat(String text);

  /// Bu cihaza acik tum uzaktan kontrol oturumlarini kapatir.
  Future<void> terminateAllHostSessions();

  Future<HostSettingsInfo> hostSettings();
  Future<void> setClipboardSync(bool enabled);
  Future<void> setLanOnly(bool enabled);
  Future<void> setRequireApproval(bool enabled);
  Future<void> setPrivacyShield(bool enabled);
  Future<void> setKeepAwake(bool enabled);
  Future<void> setStartAtBoot(bool enabled);
  Future<bool> resolveHostApproval(int approvalId, bool approved);
}

class FrbRifloBackend implements RifloBackend {
  const FrbRifloBackend();

  @override
  Future<LocalDeviceInfo> initialize(String deviceName) async =>
      _local(await frb.initDevice(deviceName: deviceName));

  @override
  Stream<DiscoveryEvent> watchDevices() => frb
      .watchDeviceEvents()
      .where((event) => event.kind != 'keepalive')
      .map(
        (event) => DiscoveryEvent(
          isFound: event.kind == 'found',
          browserReady: event.kind == 'ready',
          peerId: event.peerIdHex,
          name: event.name,
          platformText: event.platform,
          addresses: event.addrs,
          macHex: event.macHex,
        ),
      );

  @override
  Stream<HostEvent> watchHostEvents() => frb.watchHostEvents().map(
    (event) => HostEvent(
      kind: event.kind,
      peerId: event.peerIdHex,
      name: event.name,
      text: event.text,
      approvalId: event.approvalId,
    ),
  );

  @override
  Future<LocalDeviceInfo> localInfo() async =>
      _local(await frb.localDeviceInfo());

  @override
  Future<List<TrustedPeerInfo>> trustedPeers() async => [
    for (final peer in await frb.trustedPeerList())
      TrustedPeerInfo(
        id: peer.peerIdHex,
        name: peer.name,
        pairedAtUnix: peer.pairedAtUnix,
        lastUsedUnix: peer.lastUsedUnix,
        revoked: peer.revoked,
        allowsWithoutApproval: peer.allowsWithoutApproval,
      ),
  ];

  @override
  Future<void> pair(RifloDevice device, String pin) =>
      _pairResult(frb.pairDevice(peerHex: device.id, pin: pin));

  @override
  Future<void> pairRemote(String peerId, String pin) =>
      _pairResult(frb.pairRemoteDevice(peerHex: peerId, pin: pin));

  Future<void> _pairResult(Future<String> operation) async {
    try {
      final result = await operation;
      if (result == 'rejected') {
        throw const PairingException(PairingErrorKind.wrongOrExpired);
      }
    } on PairingException {
      rethrow;
    } catch (error) {
      throw _mapPairError(error);
    }
  }

  PairingException _mapPairError(Object error) {
    final text = '$error'.toLowerCase();
    if (text.contains('pin') ||
        text.contains('reject') ||
        text.contains('auth') ||
        text.contains('closed')) {
      return const PairingException(PairingErrorKind.wrongOrExpired);
    }
    if (text.contains('timeout') ||
        text.contains('unreachable') ||
        text.contains('connect')) {
      return const PairingException(PairingErrorKind.unreachable);
    }
    return PairingException(PairingErrorKind.unknown, '$error');
  }

  @override
  Future<void> forget(String peerId) => frb.revokeTrustedPeer(peerHex: peerId);

  @override
  Future<void> setPeerUnattended(String peerId, bool enabled) async =>
      frb.setPeerUnattended(peerHex: peerId, enabled: enabled);

  @override
  Future<void> setSharingEnabled(bool enabled) =>
      frb.setSharingEnabled(enabled: enabled);

  @override
  Future<String> beginPairing() => frb.beginPairing();

  @override
  Future<void> endPairing() => frb.endPairing();

  @override
  Future<String> pairingStatus() => frb.pairingStatus();

  @override
  Future<String> pairingQrPayload() => frb.pairingQrPayload();

  @override
  Future<bool> canWakeDevice(String peerId) =>
      frb.canWakeDevice(peerHex: peerId);

  @override
  Future<void> wakeDevice(String peerId) => frb.wakeDevice(peerHex: peerId);

  @override
  Future<void> hostSendChat(String text) => frb.hostSendChat(text: text);

  @override
  Future<void> terminateAllHostSessions() => frb.terminateAllHostSessions();

  @override
  Future<HostSettingsInfo> hostSettings() async {
    final dto = await frb.hostSettings();
    return HostSettingsInfo(
      sharingEnabled: dto.sharingEnabled,
      clipboardSync: dto.clipboardSync,
      lanOnly: dto.lanOnly,
      requireApproval: dto.requireApproval,
      privacyShield: dto.privacyShield,
      keepAwake: dto.keepAwake,
      startAtBoot: dto.startAtBoot,
    );
  }

  @override
  Future<void> setClipboardSync(bool enabled) =>
      frb.setHostClipboardSync(enabled: enabled);

  @override
  Future<void> setLanOnly(bool enabled) => frb.setHostLanOnly(enabled: enabled);

  @override
  Future<void> setRequireApproval(bool enabled) =>
      frb.setHostRequireApproval(enabled: enabled);

  @override
  Future<void> setPrivacyShield(bool enabled) =>
      frb.setHostPrivacyShield(enabled: enabled);

  @override
  Future<void> setKeepAwake(bool enabled) =>
      frb.setHostKeepAwake(enabled: enabled);

  @override
  Future<void> setStartAtBoot(bool enabled) =>
      frb.setHostStartAtBoot(enabled: enabled);

  @override
  Future<bool> resolveHostApproval(int approvalId, bool approved) =>
      frb.resolveHostApproval(approvalId: approvalId, approved: approved);

  LocalDeviceInfo _local(frb.LocalDeviceDto dto) => LocalDeviceInfo(
    peerId: dto.peerIdHex,
    deviceName: dto.deviceName,
    platform: dto.platform,
    sharingEnabled: dto.sharingEnabled,
    activeSessions: dto.activeSessions,
    pairingStatus: dto.pairingStatus,
    pairingPin: dto.pairingPin,
  );
}

// TrayStatusPusher testleri — durum metni semantigi (macOS HostService
// parity'si), dedupe, dil degisimi tetigi, windows-disi no-op guard.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:riflo_ui/src/app/riflo_l10n.dart';
import 'package:riflo_ui/src/app/tray_status.dart';
import 'package:riflo_ui/src/data/device_directory.dart';
import 'package:riflo_ui/src/data/device_model.dart';
import 'package:riflo_ui/src/data/riflo_backend.dart';

class _FakeBackend implements RifloBackend {
  LocalDeviceInfo local = LocalDeviceInfo.empty.copyWith(peerId: 'self');

  @override
  Future<LocalDeviceInfo> initialize(String deviceName) async => local;
  @override
  Future<LocalDeviceInfo> localInfo() async => local;
  @override
  Stream<DiscoveryEvent> watchDevices() => const Stream.empty();
  @override
  Stream<HostEvent> watchHostEvents() => const Stream.empty();
  @override
  Future<List<TrustedPeerInfo>> trustedPeers() async => const [];
  @override
  Future<HostSettingsInfo> hostSettings() async => HostSettingsInfo.empty;
  @override
  Future<void> pair(RifloDevice device, String pin) async {}
  @override
  Future<void> pairRemote(String peerId, String pin) async {}
  @override
  Future<void> forget(String peerId) async {}

  @override
  Future<void> setPeerUnattended(String peerId, bool enabled) async {}
  @override
  Future<void> setSharingEnabled(bool enabled) async {
    local = local.copyWith(sharingEnabled: enabled);
  }

  @override
  Future<String> beginPairing() async => '654321';
  @override
  Future<void> endPairing() async {}
  @override
  Future<String> pairingStatus() async => 'disarmed';
  @override
  Future<String> pairingQrPayload() async => '';
  @override
  Future<bool> canWakeDevice(String peerId) async => false;
  @override
  Future<void> wakeDevice(String peerId) async {}
  @override
  Future<void> hostSendChat(String text) async {}
  @override
  Future<void> terminateAllHostSessions() async {}
  @override
  Future<void> setClipboardSync(bool enabled) async {}
  @override
  Future<void> setLanOnly(bool enabled) async {}
  @override
  Future<void> setRequireApproval(bool enabled) async {}
  @override
  Future<void> setPrivacyShield(bool enabled) async {}
  @override
  Future<void> setKeepAwake(bool enabled) async {}
  @override
  Future<void> setStartAtBoot(bool enabled) async {}
  @override
  Future<bool> resolveHostApproval(int approvalId, bool approved) async => true;
}

/// MethodChannel alt sinifi — binary messenger mock'u yerine invokeMethod
/// override'i; kanal adi native sozlesmeyle ayni kalir.
class _RecordingChannel extends MethodChannel {
  _RecordingChannel() : super('riflo/shell');

  final List<String> texts = [];
  final List<Map<dynamic, dynamic>> payloads = [];

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'setTrayStatus' && arguments is Map) {
      texts.add(arguments['text'] as String);
      payloads.add(Map<dynamic, dynamic>.from(arguments));
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String savedPreference;

  setUp(() {
    savedPreference = RifloL10n.instance.preference;
    RifloL10n.debugStore = L10nMemoryStore();
    RifloL10n.instance.debugSetPreference('en');
  });

  tearDown(() {
    RifloL10n.instance.debugSetPreference(savedPreference);
    RifloL10n.debugStore = null;
  });

  group('statusText semantigi (macOS HostService parity)', () {
    test('sharing kapali -> remote access off', () {
      expect(
        TrayStatusPusher.statusText(sharingEnabled: false, activeSessions: 0),
        'Remote access is off',
      );
    });

    test('sharing acik + oturum yok -> ready for connections', () {
      expect(
        TrayStatusPusher.statusText(sharingEnabled: true, activeSessions: 0),
        'Ready for connections',
      );
    });

    test('tekil oturum de sayili metin kullanir', () {
      expect(
        TrayStatusPusher.statusText(sharingEnabled: true, activeSessions: 1),
        '1 device connected',
      );
    });

    test('cogul oturum sayili metin', () {
      expect(
        TrayStatusPusher.statusText(sharingEnabled: true, activeSessions: 3),
        '3 devices connected',
      );
    });

    test('sharing kapaliyken oturum sayisi metni etkilemez', () {
      expect(
        TrayStatusPusher.statusText(sharingEnabled: false, activeSessions: 2),
        'Remote access is off',
      );
    });

    test('tr dilinde lokalize', () {
      RifloL10n.instance.debugSetPreference('tr');
      expect(
        TrayStatusPusher.statusText(sharingEnabled: true, activeSessions: 1),
        '1 cihaz bağlı',
      );
      expect(
        TrayStatusPusher.statusText(sharingEnabled: false, activeSessions: 0),
        'Uzaktan erişim kapalı',
      );
    });
  });

  group('visual state ve menu payload', () {
    test('off/ready/controlled state map edilir', () {
      expect(
        TrayStatusPusher.visualState(sharingEnabled: false, activeSessions: 2),
        TrayVisualState.off,
      );
      expect(
        TrayStatusPusher.visualState(sharingEnabled: true, activeSessions: 0),
        TrayVisualState.ready,
      );
      expect(
        TrayStatusPusher.visualState(sharingEnabled: true, activeSessions: 1),
        TrayVisualState.controlled,
      );
    });

    test('payload localized menu label ve state tasir', () async {
      final backend = _FakeBackend();
      backend.local = backend.local.copyWith(
        sharingEnabled: true,
        activeSessions: 1,
      );
      final directory = RifloDirectory(backend: backend, deviceName: 'test');
      await directory.refreshLocalInfo();
      final channel = _RecordingChannel();
      final pusher = TrayStatusPusher(
        directory: directory,
        channel: channel,
        enabled: true,
      );
      pusher.start();
      await pumpEventQueue();
      expect(channel.payloads, isNotEmpty);
      final payload = channel.payloads.last;
      expect(payload['state'], 'controlled');
      expect(payload['show'], 'Show Riflo');
      expect(payload['exit'], 'Exit');
      expect(payload['disconnectAll'], 'Disconnect all');
      pusher.dispose();
    });
  });

  group('pusher davranisi', () {
    test('baslangicta mevcut durumu push eder', () async {
      final directory = RifloDirectory(
        backend: _FakeBackend(),
        deviceName: 'test',
      );
      final channel = _RecordingChannel();
      final pusher = TrayStatusPusher(
        directory: directory,
        channel: channel,
        enabled: true,
      );
      pusher.start();
      await pumpEventQueue();
      expect(channel.texts, ['Remote access is off']);
      pusher.dispose();
    });

    test('localInfo degisince tazelenir, ayni metin dedupe edilir', () async {
      final backend = _FakeBackend();
      final directory = RifloDirectory(backend: backend, deviceName: 'test');
      final channel = _RecordingChannel();
      final pusher = TrayStatusPusher(
        directory: directory,
        channel: channel,
        enabled: true,
      );
      pusher.start();
      await pumpEventQueue();
      expect(channel.texts, hasLength(1));

      backend.local = backend.local.copyWith(sharingEnabled: true);
      await directory.refreshLocalInfo();
      await pumpEventQueue();
      expect(channel.texts.last, 'Ready for connections');

      backend.local = backend.local.copyWith(activeSessions: 1);
      await directory.refreshLocalInfo();
      await pumpEventQueue();
      expect(channel.texts.last, '1 device connected');

      // Ayni state ile tekrar refresh -> yeni push yok (dedupe).
      final count = channel.texts.length;
      await directory.refreshLocalInfo();
      await pumpEventQueue();
      expect(channel.texts, hasLength(count));
      pusher.dispose();
    });

    test('dil degisimi ayni durumda yeni localized push tetikler', () async {
      final directory = RifloDirectory(
        backend: _FakeBackend(),
        deviceName: 'test',
      );
      final channel = _RecordingChannel();
      final pusher = TrayStatusPusher(
        directory: directory,
        channel: channel,
        enabled: true,
      );
      pusher.start();
      await pumpEventQueue();
      expect(channel.texts, ['Remote access is off']);

      RifloL10n.instance.debugSetPreference('tr');
      await pumpEventQueue();
      expect(channel.texts.last, 'Uzaktan erişim kapalı');
      pusher.dispose();
    });

    test('enabled=false hic push yapmaz (windows-disi guard)', () async {
      final directory = RifloDirectory(
        backend: _FakeBackend(),
        deviceName: 'test',
      );
      final channel = _RecordingChannel();
      final pusher = TrayStatusPusher(
        directory: directory,
        channel: channel,
        enabled: false,
      );
      pusher.start();
      await pumpEventQueue();
      expect(channel.texts, isEmpty);
      pusher.dispose();
    });

    test('kanal hatasi yutulur — crash yok', () async {
      final directory = RifloDirectory(
        backend: _FakeBackend(),
        deviceName: 'test',
      );
      // Mock handler yok: gercek MethodChannel invoke'da MissingPluginException
      // firlatir; pusher yutmali.
      final pusher = TrayStatusPusher(
        directory: directory,
        channel: const MethodChannel('riflo/shell'),
        enabled: true,
      );
      pusher.start();
      await pumpEventQueue();
      pusher.dispose();
    });
  });
}

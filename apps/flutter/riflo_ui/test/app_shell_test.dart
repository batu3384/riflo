import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:riflo_ui/src/app/pairing_sheet.dart';
import 'package:riflo_ui/src/app/riflo_shell.dart';
import 'package:riflo_ui/src/data/device_directory.dart';
import 'package:riflo_ui/src/data/device_model.dart';
import 'package:riflo_ui/src/data/riflo_backend.dart';
import 'package:riflo_ui/src/theme/riflo_theme.dart';

class FakeBackend implements RifloBackend {
  final StreamController<DiscoveryEvent> discovery =
      StreamController<DiscoveryEvent>.broadcast();
  final StreamController<HostEvent> host =
      StreamController<HostEvent>.broadcast();
  final Map<String, TrustedPeerInfo> trusted = {};
  LocalDeviceInfo local = LocalDeviceInfo(
    peerId: id64('a'),
    deviceName: 'Test Mac',
    platform: 'macos',
    sharingEnabled: false,
    activeSessions: 0,
    pairingStatus: 'disarmed',
    pairingPin: '',
  );
  bool failPair = false;

  @override
  Future<LocalDeviceInfo> initialize(String deviceName) async => local;
  @override
  Stream<DiscoveryEvent> watchDevices() => discovery.stream;
  @override
  Stream<HostEvent> watchHostEvents() => host.stream;
  @override
  Future<LocalDeviceInfo> localInfo() async => local;
  @override
  Future<List<TrustedPeerInfo>> trustedPeers() async => trusted.values.toList();
  @override
  Future<void> pair(RifloDevice device, String pin) async {
    if (failPair || pin != '123456') {
      throw const PairingException(PairingErrorKind.wrongOrExpired);
    }
    trusted[device.id] = TrustedPeerInfo(
      id: device.id,
      name: device.displayName,
      pairedAtUnix: 1,
      lastUsedUnix: 0,
      revoked: false,
    );
  }

  @override
  Future<void> pairRemote(String peerId, String pin) async {
    trusted[peerId] = TrustedPeerInfo(
      id: peerId,
      name: 'Remote device',
      pairedAtUnix: 1,
      lastUsedUnix: 0,
      revoked: false,
    );
  }

  @override
  Future<void> forget(String peerId) async => trusted.remove(peerId);
  @override
  Future<void> setSharingEnabled(bool enabled) async {
    local = local.copyWith(sharingEnabled: enabled);
  }

  @override
  Future<String> beginPairing() async {
    local = local.copyWith(pairingStatus: 'valid', pairingPin: '654321');
    return '654321';
  }

  @override
  Future<void> endPairing() async {
    local = local.copyWith(pairingStatus: 'disarmed', pairingPin: '');
  }

  @override
  Future<String> pairingStatus() async => local.pairingStatus;
  @override
  Future<String> pairingQrPayload() async =>
      'riflo://pair?v=1&id=${local.peerId}&pin=654321';

  @override
  Future<bool> canWakeDevice(String peerId) async => false;

  @override
  Future<void> wakeDevice(String peerId) async {}

  final List<String> hostChatSent = [];
  bool failHostChat = false;

  @override
  Future<void> hostSendChat(String text) async {
    if (failHostChat) throw StateError('aktif istemci oturumu yok');
    hostChatSent.add(text);
  }
}

String id64(String ch) => List<String>.filled(64, ch).join();

DiscoveryEvent found(String id, String name, {String platform = 'macos'}) =>
    DiscoveryEvent(
      isFound: true,
      peerId: id,
      name: name,
      platformText: platform,
      addresses: const ['192.168.1.2:1234'],
    );

Future<(RifloDirectory, FakeBackend)> pumpShell(WidgetTester tester) async {
  final backend = FakeBackend();
  final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
  await tester.pumpWidget(
    MaterialApp(
      theme: buildRifloTheme(),
      home: RifloShell(directory: directory),
    ),
  );
  await tester.pump();
  await directory.start();
  await tester.pump();
  return (directory, backend);
}

void main() {
  testWidgets('shell navigation Devices / This Mac / Settings', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpShell(tester);
    expect(find.text('Devices'), findsWidgets);
    expect(find.text('Your devices'), findsOneWidget);
    await tester.tap(find.text('This Mac'));
    await tester.pump(const Duration(milliseconds: 100));
    // Hero durum satiri — macOS fidelity geregi toggle ustu "Remote access"
    // etiketi kaldirildi; sayfa kaniti hero durum metni.
    expect(find.text('Remote access is off'), findsOneWidget);
    await tester.tap(find.text('Settings'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Paired devices'), findsOneWidget);
  });

  testWidgets('discovery found creates nearby pill and lost removes it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (directory, backend) = await pumpShell(tester);
    final id = id64('b');
    backend.discovery.add(found(id, 'Office Mac'));
    await tester.pump();
    expect(find.text('Office Mac'), findsOneWidget);
    expect(find.text('Found nearby'), findsOneWidget);
    backend.discovery.add(DiscoveryEvent(isFound: false, peerId: id));
    await tester.pump();
    expect(find.text('Office Mac'), findsNothing);
    expect(directory.devices, isEmpty);
  });

  testWidgets('pairing success moves device to saved devices', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (directory, backend) = await pumpShell(tester);
    final id = id64('c');
    backend.discovery.add(found(id, 'Studio Mac'));
    await tester.pump();
    unawaited(
      showPairingSheet(
        tester.element(find.byType(Scaffold).first),
        directory,
        directory.devices.first,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final field = find.byType(TextField).first;
    await tester.showKeyboard(field);
    tester.testTextInput.enterText('123456');
    await tester.pump();
    expect(find.text('Saved devices'), findsOneWidget);
    expect(directory.deviceById(id)?.isPaired, isTrue);
  });

  testWidgets('wrong pin shows canonical error', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (directory, backend) = await pumpShell(tester);
    final id = id64('d');
    backend.discovery.add(found(id, 'Denied Mac'));
    await tester.pump();
    unawaited(
      showPairingSheet(
        tester.element(find.byType(Scaffold).first),
        directory,
        directory.devices.first,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.showKeyboard(find.byType(TextField).first);
    tester.testTextInput.enterText('000000');
    await tester.pump();
    expect(find.textContaining('Wrong or expired code'), findsOneWidget);
  });

  test('directory merges paired trusted offline devices', () async {
    final backend = FakeBackend();
    final id = id64('e');
    backend.trusted[id] = TrustedPeerInfo(
      id: id,
      name: 'Offline Mac',
      pairedAtUnix: 2,
      lastUsedUnix: 100,
      revoked: false,
    );
    final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
    await directory.start();
    expect(directory.devices.single.displayName, 'Offline Mac');
    expect(directory.devices.single.isPaired, isTrue);
    expect(directory.devices.single.isOnline, isFalse);
  });
}

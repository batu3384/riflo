import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:riflo_ui/src/app/pairing_sheet.dart';
import 'package:riflo_ui/src/app/riflo_shell.dart';
import 'package:riflo_ui/src/app/riflo_widgets.dart';
import 'package:riflo_ui/src/app/this_device_page.dart';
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
  bool failInitialize = false;
  HostSettingsInfo settings = HostSettingsInfo.empty;

  @override
  Future<LocalDeviceInfo> initialize(String deviceName) async {
    if (failInitialize) throw StateError('backend boom');
    return local;
  }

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
    settings = _settings(sharingEnabled: enabled);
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

  int terminateAllCalls = 0;

  @override
  Future<void> terminateAllHostSessions() async {
    terminateAllCalls++;
    local = local.copyWith(activeSessions: 0);
  }

  HostSettingsInfo _settings({
    bool? sharingEnabled,
    bool? clipboardSync,
    bool? lanOnly,
    bool? requireApproval,
    bool? privacyShield,
    bool? keepAwake,
    bool? startAtBoot,
  }) => HostSettingsInfo(
    sharingEnabled: sharingEnabled ?? settings.sharingEnabled,
    clipboardSync: clipboardSync ?? settings.clipboardSync,
    lanOnly: lanOnly ?? settings.lanOnly,
    requireApproval: requireApproval ?? settings.requireApproval,
    privacyShield: privacyShield ?? settings.privacyShield,
    keepAwake: keepAwake ?? settings.keepAwake,
    startAtBoot: startAtBoot ?? settings.startAtBoot,
  );

  @override
  Future<HostSettingsInfo> hostSettings() async => settings;
  @override
  Future<void> setClipboardSync(bool enabled) async {
    settings = _settings(clipboardSync: enabled);
  }

  @override
  Future<void> setLanOnly(bool enabled) async {
    settings = _settings(lanOnly: enabled);
  }

  @override
  Future<void> setRequireApproval(bool enabled) async {
    settings = _settings(requireApproval: enabled);
  }

  @override
  Future<void> setPrivacyShield(bool enabled) async {
    settings = _settings(privacyShield: enabled);
  }

  @override
  Future<void> setKeepAwake(bool enabled) async {
    settings = _settings(keepAwake: enabled);
  }

  @override
  Future<void> setStartAtBoot(bool enabled) async {
    settings = _settings(startAtBoot: enabled);
  }

  final List<(int, bool)> approvalResolutions = [];

  @override
  Future<bool> resolveHostApproval(int approvalId, bool approved) async {
    approvalResolutions.add((approvalId, approved));
    return true;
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

  testWidgets('controlled banner disconnect-all backend terminate cagirir', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (directory, backend) = await pumpShell(tester);
    backend.local = backend.local.copyWith(
      sharingEnabled: true,
      activeSessions: 2,
    );
    await directory.refreshLocalInfo();
    await tester.tap(find.text('This Mac'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.text('This device is being controlled right now'),
      findsOneWidget,
    );
    await tester.tap(find.text('Disconnect all'));
    await tester.pump();
    expect(backend.terminateAllCalls, 1);
  });

  testWidgets('this-device trust list dot reflects real presence', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<Color> pumpClientDot({required bool online}) async {
      final backend = FakeBackend();
      backend.local = backend.local.copyWith(sharingEnabled: true);
      final id = id64(online ? 'g' : 'h');
      backend.trusted[id] = TrustedPeerInfo(
        id: id,
        name: online ? 'Online trusted' : 'Offline trusted',
        pairedAtUnix: 1,
        lastUsedUnix: 0,
        revoked: false,
      );
      final directory = RifloDirectory(
        backend: backend,
        deviceName: 'Test Mac',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: Scaffold(body: ThisDevicePage(directory: directory)),
        ),
      );
      await tester.pump();
      await directory.start();
      if (online) {
        backend.discovery.add(found(id, 'Online trusted'));
      }
      await tester.pump();

      final dots = tester
          .widgetList<StatusDot>(find.byType(StatusDot))
          .where((dot) => dot.size == 6)
          .toList();
      expect(dots, hasLength(1));
      final color = dots.single.color;
      await tester.pumpWidget(const SizedBox.shrink());
      directory.dispose();
      return color;
    }

    expect(await pumpClientDot(online: false), RifloColors.statusOff);
    expect(await pumpClientDot(online: true), RifloColors.online);
  });

  testWidgets('library summary tek yuzeyde kalir ve paired-only sayar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backend = FakeBackend();
    for (final ch in ['e', 'f']) {
      final id = id64(ch);
      backend.trusted[id] = TrustedPeerInfo(
        id: id,
        name: 'Paired $ch',
        pairedAtUnix: 1,
        lastUsedUnix: 0,
        revoked: false,
      );
    }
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
    expect(find.text('2 devices · 0 online'), findsOneWidget);
  });

  testWidgets(
    'directory starting ve failed yuzeyleri dead key degil render edilir',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final backend = FakeBackend()..failInitialize = true;
      final directory = RifloDirectory(
        backend: backend,
        deviceName: 'Test Mac',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: RifloShell(directory: directory),
        ),
      );
      await tester.pump();
      expect(find.text('Riflo is starting…'), findsOneWidget);
      await directory.start();
      await tester.pump();
      expect(find.text('Riflo could not start'), findsOneWidget);
      expect(find.textContaining('backend boom'), findsOneWidget);
    },
  );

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
    // Bos-durum kapisi radari minimum gorunum suresince tutar — icerik
    // gecisi minVisible + crossfade sonrasi tamamlanir.
    await tester.pump(const Duration(milliseconds: 2100));
    expect(find.text('Office Mac'), findsOneWidget);
    expect(find.text('Found nearby'), findsOneWidget);
    backend.discovery.add(DiscoveryEvent(isFound: false, peerId: id));
    await tester.pump();
    // Icerik -> bos gecisi crossfade ile yapilir; fade suresi gecmeden
    // eski icerik agacini terk etmez.
    await tester.pump(const Duration(milliseconds: 300));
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
    // Bos-durum kapisi: icerik gecisi minVisible + crossfade sonrasi tamamlanir.
    await tester.pump(const Duration(milliseconds: 2100));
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

  testWidgets('settings clipboard toggle rust backend ayarina bagli', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (directory, backend) = await pumpShell(tester);
    await tester.tap(find.text('Settings'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(directory.hostSettings.clipboardSync, isTrue);
    await tester.tap(find.byType(RifloToggle).first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.settings.clipboardSync, isFalse);
    expect(directory.hostSettings.clipboardSync, isFalse);
  });

  testWidgets('approval request overlay karari rust resolve api sine iletir', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (directory, backend) = await pumpShell(tester);
    backend.host.add(
      HostEvent(
        kind: 'approval_request',
        peerId: id64('f'),
        name: 'Kitchen PC',
        approvalId: 77,
      ),
    );
    await tester.pump();
    expect(find.text('Connection request'), findsOneWidget);
    expect(
      find.text('Kitchen PC wants to control this computer.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Allow'));
    await tester.pump();
    expect(backend.approvalResolutions, [(77, true)]);
    expect(directory.pendingApproval, isNull);
    expect(find.text('Connection request'), findsNothing);
  });
}

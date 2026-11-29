import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:riflo_ui/src/app/audio/audio_playback_controller.dart';
import 'package:riflo_ui/src/app/audio/pcm_audio_bridge.dart';
import 'package:riflo_ui/src/app/chat_panel.dart';
import 'package:riflo_ui/src/app/monitor_picker.dart';
import 'package:riflo_ui/src/app/riflo_strings.dart';
import 'package:riflo_ui/src/app/riflo_widgets.dart';
import 'package:riflo_ui/src/app/session_chrome.dart';
import 'package:riflo_ui/src/app/session_controller.dart';
import 'package:riflo_ui/src/app/session_page.dart';
import 'package:riflo_ui/src/app/video/video_geometry.dart';
import 'package:riflo_ui/src/app/window_fullscreen_controller.dart';
import 'package:riflo_ui/src/data/session_bridge.dart';
import 'package:riflo_ui/src/theme/riflo_theme.dart';

/// Sahte session bridge — event stream'i test kontrolunde.
class FakeSessionBridge implements RifloSessionBridge {
  final events = StreamController<SessionEvent>.broadcast();
  final sentInputs = <List<SessionInputEvent>>[];
  final monitorSelections = <int>[];
  final qualities = <int>[];
  final chats = <String>[];
  final clipboards = <String>[];
  double rtt = 12.5;

  @override
  Stream<SessionEvent> watchEvents() => events.stream;

  @override
  Future<void> sendInput(List<SessionInputEvent> ev) async =>
      sentInputs.add(ev);

  @override
  Future<void> selectMonitor(int monitorId) async =>
      monitorSelections.add(monitorId);

  @override
  Future<void> setQuality(int qualityProfile) async =>
      qualities.add(qualityProfile);

  @override
  Future<void> sendChat(String text) async => chats.add(text);

  @override
  Future<void> sendClipboardText(String text) async => clipboards.add(text);

  @override
  Future<double> measureRttMs() async => rtt;

  @override
  Future<int> sendFile(String path) async => 1;

  @override
  Future<int> sendFileInto(String path, String directory) async => 1;

  @override
  Future<void> acceptFile(int transferId, String destPath) async {}

  @override
  Future<void> rejectFile(int transferId) async {}

  @override
  Future<RemoteDirectoryListing> listDirectory(String path) async =>
      const RemoteDirectoryListing(path: '/', entries: []);

  @override
  Future<void> pullFile(String path) async {}
}

MonitorInfoData monitor(int id) => MonitorInfoData(
  monitorId: id,
  width: 1920,
  height: 1080,
  refreshMhz: 60000,
  scaleX100: 100,
  positionX: 0,
  positionY: 0,
  primary: id == 0,
);

class FakeAudioBridge implements PcmAudioBridge {
  @override
  Future<void> initialize() async {}
  @override
  Future<void> pushPcm(Uint8List data) async {}
  @override
  Future<AudioCounters?> readCounters() async => null;
  @override
  Future<void> shutdown() async {}
}

AudioPlaybackController fakeAudio() => AudioPlaybackController(
  bridge: FakeAudioBridge(),
  pcmStreamFactory: () => const Stream<Int16List>.empty(),
);

Widget wrap(Widget child) => MaterialApp(
  home: Scaffold(
    body: Stack(fit: StackFit.expand, children: [child]),
  ),
);

void main() {
  group('SessionController entegrasyonu', () {
    test('event stream dagitimi: monitor listesi/chat/pano', () async {
      final bridge = FakeSessionBridge();
      final controller = SessionController(
        bridge: bridge,
        hostIsWindows: true,
        clipboardRead: () async => null,
        clipboardWrite: (_) async {},
      );
      controller.start();
      await Future<void>.delayed(Duration.zero);

      bridge.events.add(MonitorListEvent([monitor(0), monitor(1)]));
      bridge.events.add(const ChatReceivedEvent('merhaba'));
      bridge.events.add(const ClipboardTextEvent('pano'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.monitors.monitors.length, 2);
      expect(controller.monitors.activeMonitorId, 0); // windows default
      expect(controller.chat.messages.single.text, 'merhaba');
      expect(controller.chat.unread, 1);
      controller.dispose();
    });

    test('clipboardEnabled=false iki yonu de kapatir', () async {
      final bridge = FakeSessionBridge();
      final written = <String>[];
      final controller = SessionController(
        bridge: bridge,
        hostIsWindows: true,
        clipboardEnabled: false,
        clipboardRead: () async => 'yerel',
        clipboardWrite: (text) async => written.add(text),
      );
      controller.start();
      await Future<void>.delayed(Duration.zero);
      expect(controller.clipboard.isRunning, isFalse);
      bridge.events.add(const ClipboardTextEvent('uzak'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(written, isEmpty);
      expect(bridge.clipboards, isEmpty);
      controller.dispose();
    });

    test(
      'clipboard provider degisimi acik oturumda gate i dinamik gunceller',
      () async {
        final bridge = FakeSessionBridge();
        var enabled = false;
        final written = <String>[];
        final controller = SessionController(
          bridge: bridge,
          hostIsWindows: true,
          clipboardEnabledProvider: () => enabled,
          clipboardRead: () async => null,
          clipboardWrite: (text) async => written.add(text),
          statsInterval: const Duration(milliseconds: 5),
        );
        controller.start();
        expect(controller.clipboard.isRunning, isFalse);
        enabled = true;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.clipboard.isRunning, isTrue);
        bridge.events.add(const ClipboardTextEvent('uzak'));
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(written, ['uzak']);
        controller.dispose();
      },
    );

    test(
      'setQuality wire a gider ve reconnect restore icin saklanir',
      () async {
        final bridge = FakeSessionBridge();
        final controller = SessionController(
          bridge: bridge,
          hostIsWindows: true,
          clipboardRead: () async => null,
          clipboardWrite: (_) async {},
        );
        controller.setQuality(2);
        await Future<void>.delayed(Duration.zero);
        expect(bridge.qualities, [2]);
        await controller.resendSessionState();
        expect(bridge.qualities, [2, 2]);
        controller.dispose();
      },
    );

    test(
      'resendSessionState kullanici monitor secimini de yeniden gonderir',
      () async {
        final bridge = FakeSessionBridge();
        final controller = SessionController(
          bridge: bridge,
          hostIsWindows: true,
          clipboardRead: () async => null,
          clipboardWrite: (_) async {},
        );
        await controller.monitors.select(1);
        bridge.monitorSelections.clear();
        await controller.resendSessionState();
        expect(bridge.monitorSelections, [1]);
        controller.dispose();
      },
    );
  });

  group('SessionChrome widget', () {
    testWidgets('chrome render + kalite secimi + monitor picker gorunumu', (
      tester,
    ) async {
      final bridge = FakeSessionBridge();
      final controller = SessionController(
        bridge: bridge,
        hostIsWindows: true,
        clipboardRead: () async => null,
        clipboardWrite: (_) async {},
      );
      controller.start();
      bridge.events.add(MonitorListEvent([monitor(0), monitor(1)]));
      await tester.pumpWidget(
        wrap(
          SessionChrome(
            controller: controller,
            audio: fakeAudio(),
            onSendFiles: () {},
            onBrowseFiles: () {},
            deviceName: 'Test Mac',
            onDisconnect: () {},
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Test Mac'), findsOneWidget);
      // kalite segmentleri
      expect(find.text(S.qualitySmooth), findsOneWidget);
      expect(find.text(S.qualityBalanced), findsOneWidget);
      expect(find.text(S.qualitySharp), findsOneWidget);
      // windows host — picker var ama span YOK
      expect(find.text(S.qualitySharp), findsOneWidget);

      await tester.tap(find.text(S.qualitySharp));
      await tester.pump();
      expect(controller.quality, 2);
      controller.dispose();
    });

    testWidgets('status dot maps real session phase instead of static online', (
      tester,
    ) async {
      final bridge = FakeSessionBridge();
      final controller = SessionController(
        bridge: bridge,
        hostIsWindows: true,
        clipboardRead: () async => null,
        clipboardWrite: (_) async {},
      );
      await tester.pumpWidget(
        wrap(
          SessionChrome(
            controller: controller,
            audio: fakeAudio(),
            onSendFiles: () {},
            onBrowseFiles: () {},
            deviceName: 'Test Mac',
            onDisconnect: () {},
          ),
        ),
      );
      await tester.pump();

      StatusDot dot() => tester.widget<StatusDot>(
        find.descendant(
          of: find.byType(SessionChrome),
          matching: find.byType(StatusDot),
        ),
      );

      expect(controller.phase, SessionPhase.connecting);
      expect(dot().color, RifloColors.warning);
      expect(dot().pulsing, isTrue);

      controller.start();
      await tester.pump();
      expect(dot().color, RifloColors.online);
      expect(dot().pulsing, isFalse);

      controller.markReconnecting(2);
      await tester.pump();
      expect(dot().color, RifloColors.warning);
      expect(dot().pulsing, isFalse);

      controller.markFailed();
      await tester.pump();
      expect(dot().color, RifloColors.danger);
      expect(dot().pulsing, isFalse);

      controller.markConnecting();
      await tester.pump();
      expect(controller.reconnectAttempt, 0);
      expect(dot().color, RifloColors.warning);
      expect(dot().pulsing, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('windows hostta picker Tumu secenegini GOSTERMEZ', (
      tester,
    ) async {
      final bridge = FakeSessionBridge();
      final controller = SessionController(
        bridge: bridge,
        hostIsWindows: true,
        clipboardRead: () async => null,
        clipboardWrite: (_) async {},
      );
      controller.start();
      bridge.events.add(MonitorListEvent([monitor(0), monitor(1)]));
      await tester.pumpWidget(
        wrap(
          SessionChrome(
            controller: controller,
            audio: fakeAudio(),
            onSendFiles: () {},
            onBrowseFiles: () {},
            deviceName: 'PC',
            onDisconnect: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text(S.monitorAll), findsNothing);
      controller.dispose();
    });

    testWidgets('sohbet rozeti okunmamis sayisini gosterir', (tester) async {
      final bridge = FakeSessionBridge();
      final controller = SessionController(
        bridge: bridge,
        hostIsWindows: true,
        clipboardRead: () async => null,
        clipboardWrite: (_) async {},
      );
      controller.start();
      controller.chat.receive('mesaj1');
      controller.chat.receive('mesaj2');
      await tester.pumpWidget(
        wrap(
          SessionChrome(
            controller: controller,
            audio: fakeAudio(),
            onSendFiles: () {},
            onBrowseFiles: () {},
            deviceName: 'Mac',
            onDisconnect: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text('2'), findsOneWidget);
      controller.dispose();
    });
    testWidgets('viewport mode butonlari canonical controlleri degistirir', (
      tester,
    ) async {
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 700),
        );
      await tester.pumpWidget(wrap(ViewportModeSelector(viewport: viewport)));

      expect(viewport.mode, VideoViewportMode.fit);
      await tester.tap(find.byKey(const ValueKey('viewport-zoom-in')));
      await tester.pump();
      expect(viewport.zoom, greaterThan(1));
      await tester.tap(find.byKey(const ValueKey('viewport-zoom-reset')));
      await tester.pump();
      expect(viewport.zoom, closeTo(1, 0.0001));

      await tester.tap(find.byKey(const ValueKey('viewport-mode-actual')));
      await tester.pump();
      expect(viewport.mode, VideoViewportMode.actual);
      expect(viewport.transform.scaleX, 1);

      viewport.zoomAt(2, const Offset(500, 350));
      await tester.tap(find.byKey(const ValueKey('viewport-mode-stretch')));
      await tester.pump();
      expect(viewport.mode, VideoViewportMode.stretch);
      expect(viewport.zoom, 1);
      expect(viewport.transform.videoRect.left, closeTo(0, 0.0001));
      expect(viewport.transform.videoRect.top, closeTo(0, 0.0001));
      expect(viewport.transform.videoRect.width, closeTo(1000, 0.0001));
      expect(viewport.transform.videoRect.height, closeTo(700, 0.0001));
      viewport.dispose();
    });

    testWidgets('fullscreen chrome butonu native state ile ikon degistirir', (
      tester,
    ) async {
      var nativeFullscreen = false;
      final fullscreen = WindowFullscreenController(
        supported: true,
        invoker: (method) async {
          if (method == 'enterFullscreen') nativeFullscreen = true;
          if (method == 'exitFullscreen') nativeFullscreen = false;
          return {'fullscreen': nativeFullscreen};
        },
      );
      final bridge = FakeSessionBridge();
      final controller = SessionController(
        bridge: bridge,
        hostIsWindows: true,
        clipboardRead: () async => null,
        clipboardWrite: (_) async {},
      );
      await tester.pumpWidget(
        wrap(
          SessionChrome(
            controller: controller,
            audio: fakeAudio(),
            onSendFiles: () {},
            onBrowseFiles: () {},
            deviceName: 'PC',
            fullscreen: fullscreen,
            onDisconnect: () {},
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('session-fullscreen-button')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.fullscreen), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('session-fullscreen-button')));
      await tester.pump();
      expect(fullscreen.isFullscreen, isTrue);
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      fullscreen.dispose();
      controller.dispose();
    });
  });

  group('SessionChromeAutoHide', () {
    testWidgets('4sn idle sonrasi gizlenir, top-edge hover ile geri gelir', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        wrap(const SessionChromeAutoHide(enabled: true, child: Text('chrome'))),
      );
      await tester.pump();
      AnimatedOpacity opacity() => tester.widget<AnimatedOpacity>(
        find.descendant(
          of: find.byType(SessionChromeAutoHide),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(opacity().opacity, 1);

      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(opacity().opacity, 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.moveTo(const Offset(500, 600));
      await mouse.moveTo(const Offset(500, 8));
      await tester.pump();
      expect(opacity().opacity, 1);
    });
  });

  group('ChatPanel widget', () {
    testWidgets('bos durum placeholder + mesaj gonderme akisi', (tester) async {
      final sent = <String>[];
      final chat = ChatController(send: (t) async => sent.add(t));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ChatPanel(controller: chat)),
        ),
      );
      await tester.pump();
      expect(find.text(S.chatEmptyTitle), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'selam');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(sent, ['selam']);
      expect(find.text('selam'), findsWidgets);
    });

    testWidgets('failed mesajda hata ikonu gorunur', (tester) async {
      final completer = Completer<void>();
      final chat = ChatController(send: (_) => completer.future);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ChatPanel(controller: chat)),
        ),
      );
      await tester.pump();
      chat.send('test');
      completer.completeError(StateError('x'));
      await tester.pump();
      await tester.pump();
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
    });
  });

  group('MonitorPicker widget', () {
    testWidgets('tek monitorde picker gorunmez', (tester) async {
      final sel = MonitorSelection(isWindowsHost: true, send: (_) async {});
      sel.applyMonitorList([monitor(0)]);
      await tester.pumpWidget(wrap(MonitorPicker(selection: sel)));
      await tester.pump();
      expect(find.byIcon(Icons.desktop_windows_outlined), findsNothing);
    });
  });

  test('formatBitrate insan-okunur', () {
    expect(formatBitrate(500), '500 bps');
    expect(formatBitrate(466000), '466 kbps');
    expect(formatBitrate(12500000), '12.5 Mbps');
  });
}

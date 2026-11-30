import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/cursor/remote_cursor.dart';
import 'package:riflo_ui/src/app/reconnect_controller.dart';
import 'package:riflo_ui/src/app/transfers/file_transfer_controller.dart';
import 'package:riflo_ui/src/app/video/video_geometry.dart';
import 'package:riflo_ui/src/data/session_bridge.dart';

class FakeSessionBridge implements RifloSessionBridge {
  final events = StreamController<SessionEvent>.broadcast();
  int nextId = 10;
  final accepted = <int, String>{};
  final rejected = <int>[];
  final sentPaths = <String>[];

  @override
  Stream<SessionEvent> watchEvents() => events.stream;
  @override
  Future<void> sendInput(List<SessionInputEvent> events) async {}
  @override
  Future<void> selectMonitor(int monitorId) async {}
  @override
  Future<void> setQuality(int qualityProfile) async {}
  @override
  Future<void> sendChat(String text) async {}
  @override
  Future<void> sendClipboardText(String text) async {}
  @override
  Future<double> measureRttMs() async => 1;
  @override
  Future<int> sendFile(String path) async {
    sentPaths.add(path);
    return nextId++;
  }

  @override
  Future<int> sendFileInto(String path, String directory) async {
    sentPaths.add('$directory/$path');
    return nextId++;
  }

  @override
  Future<void> acceptFile(int transferId, String destPath) async =>
      accepted[transferId] = destPath;
  @override
  Future<void> rejectFile(int transferId) async => rejected.add(transferId);
  @override
  Future<RemoteDirectoryListing> listDirectory(String path) async =>
      const RemoteDirectoryListing(path: '/', entries: []);
  @override
  Future<void> pullFile(String path) async {}
}

void main() {
  group('ReconnectController', () {
    test('1/2/4/8 backoff ile dort denemeden sonra failed', () async {
      final delays = <Duration>[];
      var attempts = 0;
      var failed = false;
      final controller = ReconnectController(
        attemptConnect: () async {
          attempts++;
          return false;
        },
        sleeper: (delay) async => delays.add(delay),
        onFailed: (_) => failed = true,
      );
      controller.connectionDropped();
      await pumpEventQueue();
      expect(delays, ReconnectController.backoff);
      expect(attempts, 4);
      expect(failed, isTrue);
    });

    test(
      'single-flight: in-flight deneme varken ikinci drop zincir baslatmaz',
      () async {
        final completer = Completer<bool>();
        var attempts = 0;
        final controller = ReconnectController(
          attemptConnect: () {
            attempts++;
            return completer.future;
          },
          sleeper: (_) async {},
        );
        controller.connectionDropped();
        await pumpEventQueue();
        controller.connectionDropped();
        await pumpEventQueue();
        expect(attempts, 1);
        completer.complete(true);
      },
    );

    test('kullanici kapatma sonrasi zincir dirilmez', () async {
      var attempts = 0;
      final controller = ReconnectController(
        attemptConnect: () async {
          attempts++;
          return false;
        },
        sleeper: (_) async {},
      );
      controller.cancel(userInitiated: true);
      controller.connectionDropped();
      await pumpEventQueue();
      expect(attempts, 0);
    });

    test('untrusted ve superseded terminal siniflandirilir', () {
      expect(
        classifyReconnectError('host rejected untrusted peer auth_failure'),
        ReconnectFailureKind.untrusted,
      );
      expect(
        classifyReconnectError('ConnectSuperseded'),
        ReconnectFailureKind.superseded,
      );
      expect(classifyReconnectError('timeout'), ReconnectFailureKind.network);
    });

    test('terminal failure sonrasi watchdog zinciri diriltemez', () async {
      var attempts = 0;
      var failures = 0;
      final controller = ReconnectController(
        attemptConnect: () async {
          attempts++;
          return false;
        },
        sleeper: (_) async {},
        onFailed: (_) => failures++,
      );
      controller.connectionDropped();
      await pumpEventQueue();
      expect(attempts, 4);
      expect(failures, 1);
      expect(controller.terminal, isTrue);

      controller.connectionDropped();
      await pumpEventQueue();
      expect(attempts, 4, reason: 'terminal failure yeni zincir baslatmamali');
      expect(failures, 1);
    });

    test(
      'cancel edilen denemenin gec completion i zinciri diriltmez',
      () async {
        final completer = Completer<bool>();
        var connected = 0;
        final controller = ReconnectController(
          attemptConnect: () => completer.future,
          sleeper: (_) async {},
          onConnected: () => connected++,
        );
        controller.connectionDropped();
        await pumpEventQueue();
        controller.cancel(userInitiated: true);
        completer.complete(true);
        await pumpEventQueue();
        expect(connected, 0);
        expect(controller.active, isFalse);
      },
    );

    test('terminal fail-fast tek failure uretir ve zinciri oldurur', () async {
      final completer = Completer<bool>();
      var attempts = 0;
      var failures = 0;
      final controller = ReconnectController(
        attemptConnect: () {
          attempts++;
          return completer.future;
        },
        sleeper: (_) async {},
        onFailed: (_) => failures++,
      );
      controller.connectionDropped();
      await pumpEventQueue();
      expect(attempts, 1);
      controller.failFastIfTerminal('host rejected untrusted peer');
      completer.complete(false);
      await pumpEventQueue();
      expect(failures, 1);
      expect(controller.terminal, isTrue);
      controller.connectionDropped();
      await pumpEventQueue();
      expect(attempts, 1);
    });
  });

  group('FileTransferController', () {
    test('eszamanli offer/progress/done transfer-id bazli ezilmez', () {
      final controller = FileTransferController(bridge: FakeSessionBridge());
      controller.handleEvent(const FileOfferEvent(1, 'a.bin', 100));
      controller.handleEvent(const FileOfferEvent(2, 'b.bin', 200));
      controller.handleEvent(
        const FileProgressEvent(
          transferId: 1,
          done: 50,
          total: 100,
          status: 0,
          isSend: false,
          terminal: false,
        ),
      );
      controller.handleEvent(
        const FileProgressEvent(
          transferId: 2,
          done: 200,
          total: 200,
          status: 1,
          isSend: false,
          terminal: true,
        ),
      );
      expect(controller.transfers[1]!.done, 50);
      expect(controller.transfers[1]!.state, TransferState.active);
      expect(controller.transfers[2]!.state, TransferState.completed);
      expect(controller.pendingOffers.map((item) => item.id), isEmpty);
      controller.dispose();
    });

    test('reject tek transferi terminal yapar digerine dokunmaz', () async {
      final bridge = FakeSessionBridge();
      final controller = FileTransferController(bridge: bridge);
      controller.handleEvent(const FileOfferEvent(1, 'a.bin', 100));
      controller.handleEvent(const FileOfferEvent(2, 'b.bin', 200));
      await controller.rejectOffer(1);
      expect(bridge.rejected, [1]);
      expect(controller.transfers[1]!.state, TransferState.rejected);
      expect(controller.transfers[2]!.state, TransferState.offered);
      controller.dispose();
    });

    test('send reject wire sonucu rejected olur, hata failed olur', () {
      final controller = FileTransferController(bridge: FakeSessionBridge());
      controller.handleEvent(
        const FileProgressEvent(
          transferId: 9,
          done: 10,
          total: 100,
          status: -4,
          isSend: true,
          terminal: true,
        ),
      );
      controller.handleEvent(
        const FileProgressEvent(
          transferId: 10,
          done: 10,
          total: 100,
          status: -3,
          isSend: true,
          terminal: true,
        ),
      );
      expect(controller.transfers[9]!.state, TransferState.rejected);
      expect(controller.transfers[10]!.state, TransferState.failed);
      controller.dispose();
    });
  });

  group('RemoteCursorController', () {
    test('bozuk bitmap reddedilir, 16 sinirinda cache temizlenir', () {
      final controller = RemoteCursorController();
      controller.handle(
        const CursorBitmapEvent(
          hash: 1,
          hotspotX: 0,
          hotspotY: 0,
          width: 2,
          height: 2,
          rgba: [0, 0, 0],
        ),
      );
      expect(controller.cacheSize, 0);
      for (var i = 0; i < 17; i++) {
        controller.handle(
          CursorBitmapEvent(
            hash: i + 2,
            hotspotX: 1,
            hotspotY: 1,
            width: 1,
            height: 1,
            rgba: const [255, 0, 0, 255],
          ),
        );
      }
      expect(controller.cacheSize, lessThanOrEqualTo(16));
      controller.dispose();
    });

    test(
      'normalize cursor pozisyonu fitContain rect matematigiyle eslesir',
      () {
        final controller = RemoteCursorController();
        controller.handle(const CursorPositionEvent(32768, 65535));
        final fitted = fitContain(
          videoWidth: 1920,
          videoHeight: 1080,
          surfaceWidth: 1000,
          surfaceHeight: 800,
        );
        final point = controller.normalizedPoint(fitted);
        expect(point.dx, closeTo(fitted.left + fitted.width / 2, 0.05));
        expect(point.dy, closeTo(fitted.top + fitted.height, 0.05));
        controller.dispose();
      },
    );
  });
}

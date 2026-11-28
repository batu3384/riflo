import 'package:flutter_test/flutter_test.dart';
import 'dart:ui' show Size;

import 'package:riflo_ui/src/data/device_directory.dart';
import 'package:riflo_ui/src/data/device_model.dart';

import 'app_shell_test.dart';

void main() {
  group('host sohbet store zinciri', () {
    test('kind=chat host eventi hostChat storeuna duser ve rozet artar', () async {
      final backend = FakeBackend();
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'merhaba'),
      );
      await Future<void>.delayed(Duration.zero);

      expect(directory.hostChat.messages.single.text, 'merhaba');
      expect(directory.hostChat.messages.single.fromMe, isFalse);
      expect(directory.hostChat.unread, 1);
    });

    test('bosta text tasiyan chat eventi storelanmaz', () async {
      final backend = FakeBackend();
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: ''),
      );
      await Future<void>.delayed(Duration.zero);

      expect(directory.hostChat.messages, isEmpty);
      expect(directory.hostChat.unread, 0);
    });

    test('chat disindaki host eventleri mesaj uretmez', () async {
      final backend = FakeBackend();
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      backend.host.add(
        HostEvent(kind: 'session_started', peerId: id64('f'), name: 'Remote'),
      );
      await Future<void>.delayed(Duration.zero);

      expect(directory.hostChat.messages, isEmpty);
    });

    test('host gonderimi backend fan-outuna iletilir ve optimistic eklenir', () async {
      final backend = FakeBackend();
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      directory.hostChat.send('  istemciye selam  ');
      await Future<void>.delayed(Duration.zero);

      expect(backend.hostChatSent, ['istemciye selam']);
      expect(directory.hostChat.messages.single.fromMe, isTrue);
      expect(directory.hostChat.messages.single.failed, isFalse);
    });

    test('aktif oturum yoksa hata mesaj uzerinde isaretlenir — sessiz kayip yok', () async {
      final backend = FakeBackend()..failHostChat = true;
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      directory.hostChat.send('kimse yok');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(backend.hostChatSent, isEmpty);
      expect(directory.hostChat.messages.single.failed, isTrue);
    });

    test('son oturum kapaninca sohbet gecmisi resetlenir — apple parity', () async {
      final backend = FakeBackend();
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'eski'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(directory.hostChat.messages, hasLength(1));

      // session_ended + activeSessions == 0 → store reset.
      backend.host.add(
        HostEvent(kind: 'session_ended', peerId: id64('f'), name: 'Remote'),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(directory.hostChat.messages, isEmpty);
      expect(directory.hostChat.unread, 0);
    });

    test('baska istemci hala bagliysa gecmis korunur', () async {
      final backend = FakeBackend();
      backend.local = backend.local.copyWith(activeSessions: 1);
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'kalsin'),
      );
      await Future<void>.delayed(Duration.zero);

      // session_ended ama hala 1 aktif oturum var — reset yok.
      backend.local = backend.local.copyWith(activeSessions: 1);
      backend.host.add(
        HostEvent(kind: 'session_ended', peerId: id64('f'), name: 'Remote'),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(directory.hostChat.messages, hasLength(1));
    });

    test('rozet panel acilinca sifirlanir', () async {
      final backend = FakeBackend();
      final directory = RifloDirectory(backend: backend, deviceName: 'Test Mac');
      await directory.start();

      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'a'),
      );
      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'b'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(directory.hostChat.unread, 2);

      directory.hostChat.setPanelOpen(true);
      expect(directory.hostChat.unread, 0);
    });
  });

  group('host sohbet UI yuzeyi', () {
    testWidgets('Bu Mac sayfasinda sohbet karti mesaj acildiginda panel icerir', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final (directory, backend) = await pumpShell(tester);

      // Sohbet karti yalnizca sharing acikken render edilir; sharing degisimi
      // host eventi uzerinden directory'ye yayilir (production akisiyla ayni).
      await backend.setSharingEnabled(true);
      backend.host.add(
        HostEvent(kind: 'session_started', peerId: id64('f'), name: 'Remote'),
      );
      await tester.pump();
      await tester.pump();

      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'selam host'),
      );
      await tester.pump();

      await tester.tap(find.text('This Mac'));
      await tester.pump(const Duration(milliseconds: 100));

      // Kart kaydirma alaninin alt katmanlarinda olabilir — gorunume tasi.
      await tester.ensureVisible(find.text('Open chat'));
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('Open chat'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('selam host'), findsOneWidget);
      // Panel acildi — rozet sifirlanir.
      expect(directory.hostChat.unread, 0);
    });

    testWidgets('sidebar Bu Mac satirinda okunmamis rozeti gorunur', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final (_, backend) = await pumpShell(tester);

      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'x'),
      );
      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'y'),
      );
      backend.host.add(
        HostEvent(kind: 'chat', peerId: id64('f'), name: 'Remote', text: 'z'),
      );
      await tester.pump();

      // Sidebar rozeti: kullanici Devices sekmesindeyken bile gorunur.
      expect(find.text('3'), findsWidgets);
    });
  });
}

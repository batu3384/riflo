import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/chat_panel.dart';
import 'package:riflo_ui/src/app/clipboard_sync.dart';

void main() {
  group('ChatController', () {
    test('bos/trim mesaj gonderilmez', () {
      final sent = <String>[];
      final chat = ChatController(send: (t) async => sent.add(t));
      chat.send('   ');
      chat.send('');
      expect(sent, isEmpty);
      expect(chat.messages, isEmpty);
    });

    test('gonderim optimistic eklenir ve trim edilir', () async {
      final sent = <String>[];
      final chat = ChatController(send: (t) async => sent.add(t));
      chat.send('  merhaba  ');
      expect(chat.messages.single.text, 'merhaba');
      expect(chat.messages.single.fromMe, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(sent, ['merhaba']);
    });

    test('panel kapaliyken gelen mesaj okunmamis rozeti artirir', () {
      final chat = ChatController(send: (_) async {});
      chat.receive('selam');
      chat.receive('nasilsin');
      expect(chat.unread, 2);
      chat.markRead();
      expect(chat.unread, 0);
    });

    test('panel acikken gelen mesaj rozet artirmaz', () {
      final chat = ChatController(send: (_) async {});
      chat.setPanelOpen(true);
      chat.receive('selam');
      expect(chat.unread, 0);
    });

    test('gonderim hatasi mesaj uzerinde isaretlenir — sessiz kayip yok', () async {
      final completer = Completer<void>();
      final chat = ChatController(send: (_) => completer.future);
      chat.send('test');
      completer.completeError(StateError('session closed'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(chat.messages.single.failed, isTrue);
    });

    test('200 mesaj tavani — en eskisi duser', () {
      final chat = ChatController(send: (_) async {});
      for (var i = 0; i < 210; i++) {
        chat.receive('mesaj $i');
      }
      expect(chat.messages.length, 200);
      expect(chat.messages.first.text, 'mesaj 10');
    });
  });

  group('ClipboardSyncController', () {
    test('yerel degisim hosta gonderilir, ayni metin tekrar gonderilmez', () async {
      final sent = <String>[];
      var local = 'ilk';
      final clip = ClipboardSyncController(
        send: (t) async => sent.add(t),
        readLocal: () async => local,
        writeLocal: (_) async {},
      );
      await clip.pollNow();
      expect(sent, ['ilk']);
      await clip.pollNow();
      expect(sent, ['ilk']); // degisim yok — tekrar yok
      local = 'ikinci';
      await clip.pollNow();
      expect(sent, ['ilk', 'ikinci']);
    });

    test('uzaktan uygulanan metin echo yankilanmaz', () async {
      final sent = <String>[];
      var local = '';
      final clip = ClipboardSyncController(
        send: (t) async => sent.add(t),
        readLocal: () async => local,
        writeLocal: (t) async => local = t,
      );
      await clip.applyRemoteText('host-kopyaladi');
      expect(local, 'host-kopyaladi');
      await clip.pollNow();
      expect(sent, isEmpty); // echo bastirildi
    });

    test('uzak metin sonrasi yerel yeni kopya gonderilir', () async {
      final sent = <String>[];
      var local = '';
      final clip = ClipboardSyncController(
        send: (t) async => sent.add(t),
        readLocal: () async => local,
        writeLocal: (t) async => local = t,
      );
      await clip.applyRemoteText('uzak');
      local = 'yerel-yeni';
      await clip.pollNow();
      expect(sent, ['yerel-yeni']);
    });

    test('bos metin hic gonderilmez', () async {
      final sent = <String>[];
      final clip = ClipboardSyncController(
        send: (t) async => sent.add(t),
        readLocal: () async => '',
        writeLocal: (_) async {},
      );
      await clip.pollNow();
      expect(sent, isEmpty);
    });

    test('pano okuma hatasi sessizce atlanir', () async {
      final sent = <String>[];
      final clip = ClipboardSyncController(
        send: (t) async => sent.add(t),
        readLocal: () async => throw StateError('no clipboard'),
        writeLocal: (_) async {},
      );
      await clip.pollNow();
      expect(sent, isEmpty);
    });

    test('gonderim hatasi sonraki poll tekrar denemez — spam yok', () async {
      var attempts = 0;
      final clip = ClipboardSyncController(
        send: (t) async {
          attempts++;
          throw StateError('closed');
        },
        readLocal: () async => 'metin',
        writeLocal: (_) async {},
      );
      await clip.pollNow();
      await clip.pollNow();
      expect(attempts, 1);
    });
  });
}

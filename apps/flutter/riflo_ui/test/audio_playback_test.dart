import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/audio/audio_playback_controller.dart';
import 'package:riflo_ui/src/app/audio/pcm_audio_bridge.dart';

class FakeAudioBridge implements PcmAudioBridge {
  final List<Uint8List> pushed = [];
  int initCalls = 0;
  int shutdownCalls = 0;
  bool failInit = false;
  bool failPush = false;

  @override
  Future<void> initialize() async {
    initCalls++;
    if (failInit) throw StateError('cikis aygiti yok');
  }

  @override
  Future<void> pushPcm(Uint8List data) async {
    if (failPush) throw StateError('kanal hatasi');
    pushed.add(Uint8List.fromList(data));
  }

  @override
  Future<AudioCounters?> readCounters() async => const AudioCounters(
    framesWritten: 1,
    framesPlayed: 1,
    underruns: 0,
    droppedOverflow: 0,
    ringMs: 40,
  );

  @override
  Future<void> shutdown() async {
    shutdownCalls++;
  }
}

void main() {
  group('AudioPlaybackController', () {
    test('pcm frame byte-exact native hatta iletilir', () async {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      expect(bridge.initCalls, 1);

      // 20ms stereo frame — 1920 ornek: 100, -100, 200, -200, ...
      final samples = Int16List(1920);
      for (var i = 0; i < samples.length; i += 2) {
        samples[i] = 100;
        samples[i + 1] = -100;
      }
      source.add(samples);
      await Future<void>.delayed(Duration.zero);

      expect(audio.framesForwarded, 1);
      expect(bridge.pushed, hasLength(1));
      // Byte-exactlik: LE i16 — 100 = 0x64 0x00, -100 = 0x9C 0xFF.
      final bytes = bridge.pushed.single;
      expect(bytes.lengthInBytes, 3840);
      expect(bytes[0], 0x64);
      expect(bytes[1], 0x00);
      expect(bytes[2], 0x9C);
      expect(bytes[3], 0xFF);

      await audio.dispose();
      await source.close();
    });

    test('bos keepalive frame native hatta iletilmez', () async {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      source.add(Int16List(0));
      source.add(Int16List(0));
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);

      expect(audio.keepaliveSkipped, 2);
      expect(bridge.pushed, hasLength(1));
      // Keepalive'lar framesReceived sayacini da sisirmez — sayac gercek
      // frame yogunlugunu olcer.
      expect(audio.framesReceived, 1);

      await audio.dispose();
      await source.close();
    });

    test('tekrarli start no-op — reconnect tek dinleyiciyle devam eder', () {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      var factoryCalls = 0;
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () {
          factoryCalls++;
          return source.stream;
        },
      );
      audio.start();
      audio.start();
      audio.start();
      expect(factoryCalls, 1);
      expect(bridge.initCalls, 1);
    });

    test('mute frame forwarding gate eder, unmute akisi geri acar', () async {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.pushed, hasLength(1));

      audio.setMuted(true);
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.pushed, hasLength(1));
      expect(audio.framesReceived, 2);
      expect(audio.framesForwarded, 1);

      audio.setMuted(false);
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.pushed, hasLength(2));
      await audio.dispose();
      await source.close();
    });

    test('stop subscription iptal + native shutdown', () async {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      await audio.stop();
      expect(bridge.shutdownCalls, 1);

      // stop sonrasi gelen frame iletilmez.
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.pushed, isEmpty);

      await source.close();
    });

    test(
      'native init hatasi sessizce yutulur — ses video oturumunu kirmaz',
      () async {
        final bridge = FakeAudioBridge()..failInit = true;
        final source = StreamController<Int16List>();
        final audio = AudioPlaybackController(
          bridge: bridge,
          pcmStreamFactory: () => source.stream,
        );
        // Hata firlatilmamali — catchError zinciri async bosaltilir.
        audio.start();
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(audio.isRunning, isTrue);
        await audio.dispose();
        await source.close();
      },
    );

    test('push hatasi sayaclara islenir, zincir durmaz', () async {
      final bridge = FakeAudioBridge()..failPush = true;
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(audio.bridgeErrors, 1);
      // Hata sonrasi akis devam eder — tek frame hatasi hat kapatmaz.
      bridge.failPush = false;
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.pushed, hasLength(1));
      await audio.dispose();
      await source.close();
    });

    test('stream error ses katmanini oldurmez', () async {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      source.addError(StateError('oturum koptu'));
      await Future<void>.delayed(Duration.zero);
      // Hata sonrasi hala calisiyor — reconnect sayfa duzeyinde yonetilir.
      expect(audio.isRunning, isTrue);
      await audio.dispose();
      await source.close();
    });

    test('dispose sonrasi gelen frame iletilmez ve restart kapanir', () async {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      await audio.dispose();
      source.add(Int16List(1920));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.pushed, isEmpty);
      // dispose sonrasi start no-op — sayfa yikiminda zombie dinleyici yok.
      audio.start();
      expect(audio.isRunning, isFalse);
      await source.close();
    });

    test('readCounters native degerleri tasir', () async {
      final bridge = FakeAudioBridge();
      final source = StreamController<Int16List>();
      final audio = AudioPlaybackController(
        bridge: bridge,
        pcmStreamFactory: () => source.stream,
      );
      audio.start();
      final counters = await audio.readCounters();
      expect(counters, isNotNull);
      expect(counters!.ringMs, 40);
      await audio.dispose();
      await source.close();
    });
  });
}

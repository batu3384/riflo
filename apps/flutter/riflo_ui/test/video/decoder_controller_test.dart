import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/video/decoder_controller.dart';

import 'hevc_bitstream_test.dart' show accessUnit, annexbUnit;

/// Parametre seti tasıyan keyframe — [salt] set icerigini degistirir
/// (hash degisimini tetikler).
Uint8List keyframe({int salt = 0}) {
  final out = BytesBuilder();
  for (final type in [32, 33, 34]) {
    const len = 2 + 6;
    out.addByte(0);
    out.addByte(0);
    out.addByte(0);
    out.addByte(len);
    out.add([type << 1, 0x01]);
    out.add([salt, 0xAB, 0xAB, 0xAB, 0xAB, 0xAB]);
  }
  // IDR slice nal
  final idr = accessUnit([(type: 19, payload: 40)]);
  out.add(idr);
  return out.toBytes();
}

Uint8List delta() => accessUnit([(type: 1, payload: 40)]);

void main() {
  group('keyframe gate', () {
    test('fresh controller ilk keyframe oncesi delta dusurur', () {
      final c = DecoderController();
      expect(c.decide(delta(), keyframe: false).forward, isFalse);
      expect(c.droppedGate, 1);
    });

    test('ilk keyframe iletilir + reconfigure (hic hash yoktu)', () {
      final c = DecoderController();
      final decision = c.decide(keyframe(), keyframe: true);
      expect(decision.forward, isTrue);
      expect(decision.reconfigure, isTrue);
      expect(c.keyframesForwarded, 1);
    });

    test('keyframe sonrasi delta iletilir', () {
      final c = DecoderController();
      c.decide(keyframe(), keyframe: true);
      expect(c.decide(delta(), keyframe: false).forward, isTrue);
    });
  });

  group('reconfigure yalniz hash degisiminde', () {
    test('ayni setlerle tekrar keyframe — reconfigure YOK', () {
      final c = DecoderController();
      expect(c.decide(keyframe(), keyframe: true).reconfigure, isTrue);
      expect(c.decide(keyframe(), keyframe: true).reconfigure, isFalse);
      expect(c.decide(keyframe(), keyframe: true).reconfigure, isFalse);
      expect(c.reconfigures, 1);
    });

    test('set degisince reconfigure — bir kez', () {
      final c = DecoderController();
      c.decide(keyframe(salt: 0), keyframe: true);
      expect(c.decide(keyframe(salt: 7), keyframe: true).reconfigure, isTrue);
      expect(c.decide(keyframe(salt: 7), keyframe: true).reconfigure, isFalse);
      expect(c.reconfigures, 2);
    });

    test('reconfigure sonrasi gate acilmis kalir — keyframe zaten decode edilebilir',
        () {
      final c = DecoderController();
      c.decide(keyframe(salt: 0), keyframe: true);
      c.decide(delta(), keyframe: false);
      // resolution switch: yeni setli keyframe gecer, gate kapanmaz cunku
      // bu keyframe'in kendisi fresh decoder'i besler.
      final decision = c.decide(keyframe(salt: 9), keyframe: true);
      expect(decision.forward, isTrue);
      expect(decision.reconfigure, isTrue);
    });
  });

  group('recovery', () {
    test("recovery delta frame'leri dusurur, ilk keyframe gecer", () {
      final c = DecoderController();
      c.decide(keyframe(), keyframe: true);
      c.enterRecovery();
      expect(c.decide(delta(), keyframe: false).forward, isFalse);
      expect(c.droppedRecovery, 1);
      final decision = c.decide(keyframe(), keyframe: true);
      expect(decision.forward, isTrue);
      // recovery sonrasi normal akis devam eder
      expect(c.decide(delta(), keyframe: false).forward, isTrue);
    });

    test('enterRecovery keyframe istegi bayragi birakir — tek seferlik', () {
      final c = DecoderController();
      expect(c.consumeKeyframeRequest(), isFalse);
      c.enterRecovery();
      expect(c.consumeKeyframeRequest(), isTrue);
      expect(c.consumeKeyframeRequest(), isFalse);
    });

    test('tekrarli enterRecovery bayragi yenilemez — istek zaten yolda', () {
      final c = DecoderController();
      c.enterRecovery();
      expect(c.consumeKeyframeRequest(), isTrue);
      c.enterRecovery();
      expect(c.consumeKeyframeRequest(), isFalse);
    });
  });

  group('protokol gozetimi', () {
    test('annexb frame iletilmez — format sayaci islenir', () {
      final c = DecoderController();
      final decision = c.decide(annexbUnit([40]), keyframe: false);
      expect(decision.forward, isFalse);
      expect(decision.dropReason, 'format');
      expect(c.droppedFormat, 1);
    });

    test('cop veri format drop', () {
      final c = DecoderController();
      expect(
        c.decide(Uint8List.fromList([7, 7, 7, 7, 7]), keyframe: true).forward,
        isFalse,
      );
      expect(c.droppedFormat, 1);
    });
  });

  group('reset', () {
    test("reset gate'i kapatir ve sayaclari sifirlar — fresh decoder keyframe ister",
        () {
      final c = DecoderController();
      c.decide(keyframe(), keyframe: true);
      c.decide(delta(), keyframe: false);
      c.reset();
      expect(c.decide(delta(), keyframe: false).forward, isFalse);
      expect(c.forwarded, 0);
      expect(c.reconfigures, 0);
      // reset sonrasi ayni keyframe yeniden reconfigure uretir — fresh decoder
      final decision = c.decide(keyframe(), keyframe: true);
      expect(decision.reconfigure, isTrue);
    });
  });
}

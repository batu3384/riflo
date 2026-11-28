import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/video/hevc_bitstream.dart';

/// Test access unit builder — length-prefixed wire formati.
Uint8List accessUnit(List<({int type, int payload})> nals) {
  final out = BytesBuilder();
  for (final nal in nals) {
    // HEVC NAL header 2 bayt: forbidden_zero(1) + type(6) + layer(6+1) + tid(3)
    // type alani ilk baytin bit 1-6'si: byte0 = type << 1
    final header = [nal.type << 1, 0x01];
    final len = header.length + nal.payload;
    out.addByte((len >> 24) & 0xFF);
    out.addByte((len >> 16) & 0xFF);
    out.addByte((len >> 8) & 0xFF);
    out.addByte(len & 0xFF);
    out.add(header);
    out.add(List<int>.filled(nal.payload, 0xAB));
  }
  return out.toBytes();
}

Uint8List annexbUnit(List<int> nalPayloads) {
  final out = BytesBuilder();
  for (final size in nalPayloads) {
    out.add(const [0, 0, 0, 1]);
    out.add(List<int>.filled(size, 0xCD));
  }
  return out.toBytes();
}

void main() {
  group('splitLengthPrefixed', () {
    test('tek nal cozumlenir — type/offset/length dogru', () {
      final data = accessUnit([(type: 1, payload: 10)]);
      final nals = splitLengthPrefixed(data);
      expect(nals, hasLength(1));
      expect(nals.single.type, 1);
      expect(nals.single.offset, 4);
      expect(nals.single.length, 12); // 2 header + 10 payload
    });

    test('coklu nal — keyframe vps/sps/pps/idr dizisi', () {
      final data = accessUnit([
        (type: 32, payload: 8),
        (type: 33, payload: 12),
        (type: 34, payload: 4),
        (type: 19, payload: 500),
      ]);
      final nals = splitLengthPrefixed(data);
      expect(nals.map((n) => n.type), [32, 33, 34, 19]);
      // offset'ler zincirleme: her nal 4 prefix + 2 header + payload
      expect(nals[0].offset, 4);
      expect(nals[1].offset, 4 + 10 + 4);
      expect(nals[2].offset, 4 + 10 + 4 + 14 + 4);
    });

    test('truncated son nal durdurur ama oncekiler korunur', () {
      final good = accessUnit([(type: 1, payload: 6)]);
      final truncated = Uint8List.fromList([...good, 0, 0, 0, 50, 0x02]);
      final nals = splitLengthPrefixed(truncated);
      expect(nals, hasLength(1));
    });

    test('len < 2 malformed sayilir — parse durur', () {
      final data = Uint8List.fromList([0, 0, 0, 1, 0x40]);
      expect(splitLengthPrefixed(data), isEmpty);
    });

    test('bos input bos liste', () {
      expect(splitLengthPrefixed(Uint8List(0)), isEmpty);
    });
  });

  group('detectHevcFormat', () {
    test('canonical length-prefixed tespit edilir', () {
      final data = accessUnit([(type: 1, payload: 20)]);
      expect(detectHevcFormat(data), HevcWireFormat.lengthPrefixed);
    });

    test('annexb 4-byte start code tespit edilir', () {
      final data = annexbUnit([30, 40]);
      expect(detectHevcFormat(data), HevcWireFormat.annexb);
    });

    test('annexb 3-byte start code tespit edilir', () {
      final data = Uint8List.fromList([0, 0, 1, 0x26, 0x01, 0xAA, 0xBB]);
      expect(detectHevcFormat(data), HevcWireFormat.annexb);
    });

    test('cop veri unknown', () {
      final data = Uint8List.fromList([9, 9, 9, 9, 9, 9, 9]);
      expect(detectHevcFormat(data), HevcWireFormat.unknown);
    });

    test('kisa veri unknown', () {
      expect(detectHevcFormat(Uint8List(3)), HevcWireFormat.unknown);
    });
  });

  group('extractParameterSets + hash', () {
    test('keyframe uclemesi cikarilir, hash deterministic', () {
      final data = accessUnit([
        (type: 32, payload: 8),
        (type: 33, payload: 12),
        (type: 34, payload: 4),
        (type: 19, payload: 100),
      ]);
      final sets = extractParameterSets(data);
      expect(sets, isNotNull);
      expect(sets!.vps.length, 10);
      expect(sets.sps.length, 14);
      expect(sets.pps.length, 6);
      final again = extractParameterSets(data);
      expect(again!.hash, sets.hash);
    });

    test('delta frame set icermez — null', () {
      final data = accessUnit([(type: 1, payload: 100)]);
      expect(extractParameterSets(data), isNull);
    });

    test('hash icerik degisimine duyarli', () {
      Uint8List variant(int salt) {
        final out = BytesBuilder();
        for (final type in [32, 33, 34]) {
          final len = 2 + 6;
          out.addByte(0);
          out.addByte(0);
          out.addByte(0);
          out.addByte(len);
          out.add([type << 1, 0x01]);
          out.add([salt, 0xAB, 0xAB, 0xAB, 0xAB, 0xAB]);
        }
        return out.toBytes();
      }

      final a = extractParameterSets(variant(1));
      final b = extractParameterSets(variant(2));
      final a2 = extractParameterSets(variant(1));
      expect(a!.hash, isNot(b!.hash));
      expect(a.hash, a2!.hash);
    });
  });

  group('isCanonicalLengthPrefixed', () {
    test('tam tuketilen gecerli', () {
      expect(isCanonicalLengthPrefixed(accessUnit([(type: 1, payload: 5)])),
          isTrue);
    });

    test('trailing cop byte canonical degil', () {
      final data = accessUnit([(type: 1, payload: 5)]);
      expect(isCanonicalLengthPrefixed(Uint8List.fromList([...data, 0])),
          isFalse);
    });

    test('bos input false', () {
      expect(isCanonicalLengthPrefixed(Uint8List(0)), isFalse);
    });
  });
}

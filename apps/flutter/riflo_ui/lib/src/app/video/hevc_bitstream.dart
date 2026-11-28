// HEVC bitstream yardimcilari — wire formati length-prefixed (hvcc tarzi):
// her NAL oncesinde 4 bayt big-endian uzunluk. Annexb DEGIL — host tarafinda
// encoder ciktisi annexb_to_length_prefixed'den gecirilir (AGENTS.md wire
// standardi). Bu saf Dart parser native decode oncesi politika kararlari
// (parametre seti degisimi, keyframe gate) icin kullanilir; byte seviyesinde
// kopya yapmaz, offset/length view'lari dondurur.

import 'dart:typed_data';

/// HEVC NAL unit type sabitleri (header ilk baytinin (b >> 1) & 0x3F'i).
abstract final class HevcNalType {
  static const int trailingNut = 1; // non-IDR slice
  static const int idrWRadl = 19;
  static const int idrNLP = 20;
  static const int vps = 32;
  static const int sps = 33;
  static const int pps = 34;

  /// IDR turleri — bunlari tasiyan access unit keyframe'dir.
  static bool isIdr(int type) => type == idrWRadl || type == idrNLP;
}

/// Length-prefixed access unit icindeki tek bir NAL'in gorunumu.
/// [offset]/[length] orijinal buffer icindeki NAL payload konumudur
/// (uzunluk prefix'i dahil degil). Kopya yok.
class HevcNalView {
  const HevcNalView({
    required this.type,
    required this.offset,
    required this.length,
  });

  final int type;
  final int offset;
  final int length;

  bool get isParameterSet =>
      type >= HevcNalType.vps && type <= HevcNalType.pps;
}

/// Length-prefixed access unit'i NAL listesine cozer.
///
/// Strict degil tolerant: bozuk/truncated suffix'te durur ve o ana kadar
/// cozulen gecerli NAL'lari dondurur (wire'daki tek bozuk frame tum oturumu
/// oldurmemeli; cop frame'in decode'a gitmemesine controller karar verir).
/// Hic gecerli NAL yoksa bos liste doner.
List<HevcNalView> splitLengthPrefixed(Uint8List data) {
  final nals = <HevcNalView>[];
  var cursor = 0;
  final end = data.length;
  while (cursor + 4 <= end) {
    final len = (data[cursor] << 24) |
        (data[cursor + 1] << 16) |
        (data[cursor + 2] << 8) |
        data[cursor + 3];
    final nalStart = cursor + 4;
    // HEVC NAL header 2 bayt — len < 2 malformed; buffer disina tasan truncated.
    if (len < 2 || nalStart + len > end) break;
    final type = (data[nalStart] >> 1) & 0x3F;
    nals.add(HevcNalView(type: type, offset: nalStart, length: len));
    cursor = nalStart + len;
  }
  return nals;
}

/// Buffer'in bastan sona canonical length-prefixed tuketilip tuketilmedigi.
/// Wire uyumluluk dogrulamasi icin: trailing cop byte varsa canonical degil.
bool isCanonicalLengthPrefixed(Uint8List data) {
  if (data.isEmpty) return false;
  var cursor = 0;
  final end = data.length;
  while (cursor + 4 <= end) {
    final len = (data[cursor] << 24) |
        (data[cursor + 1] << 16) |
        (data[cursor + 2] << 8) |
        data[cursor + 3];
    final nalStart = cursor + 4;
    if (len < 2 || nalStart + len > end) return false;
    cursor = nalStart + len;
  }
  return cursor == end;
}

enum HevcWireFormat { lengthPrefixed, annexb, unknown }

/// Wire format tespiti — teshis ve protokol ihlali sayaclari icin.
///
/// Karar sirasi onemli: annexb start-code'lari (00 00 01 / 00 00 00 01)
/// length-prefixed parse'ta da kucuk uzunluklar uretebilir; canonical
/// length-prefixed tum buffer'i tuketir — annexb hicbir zaman canonical
/// length-prefixed parse'a tam oturmaz (start code oncesi uzunluk alani
/// devasa cikar ya da 00 00 01 NAL icinde EPB yuzunden bulunmaz).
HevcWireFormat detectHevcFormat(Uint8List data) {
  if (data.length < 5) return HevcWireFormat.unknown;
  if (isCanonicalLengthPrefixed(data)) return HevcWireFormat.lengthPrefixed;
  final b0 = data[0], b1 = data[1], b2 = data[2], b3 = data[3];
  final hasStartCode = (b0 == 0 && b1 == 0 && b2 == 1) ||
      (b0 == 0 && b1 == 0 && b2 == 0 && b3 == 1);
  if (hasStartCode) return HevcWireFormat.annexb;
  return HevcWireFormat.unknown;
}

/// VPS/SPS/PPS uclemesi — keyframe'lerde gomulu gelir. Hash byte-esitligi
/// uzerinden: ayni parametre setleriyle decoder reconfigure EDILMEZ
/// (DecodeEngine'de duzelttigimiz bug sinifi: fresh decoder her zaman
/// keyframe ister, gereksiz reconfigure delta corrupt eder).
class HevcParameterSets {
  HevcParameterSets({
    required this.vps,
    required this.sps,
    required this.pps,
  });

  /// Buffer icine view — kopya yok, sahibi access unit'tir.
  final Uint8List vps;
  final Uint8List sps;
  final Uint8List pps;

  /// FNV-1a 64-bit — vps/sps/pps byte-esitlik hash'i. Dart int 64-bit
  /// signed; xor/shift sonuclari native'de maskeleme gerektirmez cunku
  /// FNV tum xor-multiply adimlari mod 2^64'te tanimli ve Dart vm'de
  /// integer aritmetigi wrap-around mod 2^64'tur.
  int get hash {
    var h = 0xcbf29ce484222325;
    const prime = 0x100000001b3;
    int absorb(Uint8List bytes) {
      for (final b in bytes) {
        h = ((h ^ b) * prime) & 0xFFFFFFFFFFFFFFFF;
      }
      return h;
    }

    absorb(vps);
    absorb(sps);
    absorb(pps);
    return h;
  }
}

/// Access unit icindeki parametre setlerini cikarir. Ucu de yoksa null
/// doner — delta frame'lerde (ve bazi keyframe disi AU'larda) set olmaz,
/// bu normaldir; karar verici yalniz keyframe'lerde cagirir.
///
/// [nals] onceden cozulmussu tekrar parse edilmez.
HevcParameterSets? extractParameterSets(Uint8List accessUnit,
    [List<HevcNalView>? nals]) {
  final list = nals ?? splitLengthPrefixed(accessUnit);
  Uint8List? vps;
  Uint8List? sps;
  Uint8List? pps;
  for (final nal in list) {
    if (!nal.isParameterSet) continue;
    final view = Uint8List.view(
      accessUnit.buffer,
      accessUnit.offsetInBytes + nal.offset,
      nal.length,
    );
    switch (nal.type) {
      case HevcNalType.vps:
        vps = view;
      case HevcNalType.sps:
        sps = view;
      case HevcNalType.pps:
        pps = view;
    }
  }
  if (vps == null || sps == null || pps == null) return null;
  return HevcParameterSets(vps: vps, sps: sps, pps: pps);
}

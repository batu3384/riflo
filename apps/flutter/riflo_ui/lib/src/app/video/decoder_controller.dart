import 'dart:typed_data';

import 'hevc_bitstream.dart';

/// Decoder controller'in tek frame icin urettigi karar.
class FrameDecision {
  const FrameDecision._({
    required this.forward,
    this.reconfigure = false,
    this.dropReason,
  });

  /// Frame native decoder'a iletilmeli. [reconfigure] true ise native once
  /// bu keyframe'deki parametre setleriyle session'i yeniden kurar.
  const FrameDecision.forward({bool reconfigure = false})
      : this._(forward: true, reconfigure: reconfigure);

  /// Frame iletilmemeli. [dropReason] istatistik/teshis icin kategorik.
  const FrameDecision.drop(String reason)
      : this._(forward: false, dropReason: reason);

  final bool forward;
  final bool reconfigure;
  final String? dropReason;
}

/// Wire frame'in native decode pipeline'ina akma politikasini yoneten saf
/// durum makinesi — Flutter/native bagimliligi yok, birim testli.
///
/// Sorumluluklar:
/// 1. Keyframe gate: fresh (ya da reconfigure edilmis) decoder her zaman once
///    keyframe ister — gate acik degilken delta frame'ler iletilmez. Gate
///    reconfigure'da kapanir, ilk iletilen keyframe'de acilir.
/// 2. Reconfigure karari: parametre seti hash'i (byte-esitlik) degistiginde
///    BIR KEZ — her keyframe'de degil. Setler yalniz keyframe'lerde tasinir.
/// 3. Recovery: sikisma/decoder hatasi sonrasi tum frame'ler ilk keyframe'e
///    kadar dusurulur (delta zinciri corrupt'tur, decode etmek israf).
/// 4. Protokol gozetimi: length-prefixed olmayan ya da hic NAL cozulemeyen
///    frame'ler iletilmez, sayaclara islenir.
class DecoderController {
  int? _appliedParamSetHash;
  bool _needsKeyframe = true;
  bool _recovery = false;

  // Sayaclar — stats overlay ve teshis icin.
  int forwarded = 0;
  int droppedGate = 0;
  int droppedRecovery = 0;
  int droppedFormat = 0;
  int reconfigures = 0;
  int keyframesForwarded = 0;

  /// Recovery sonrasi host'tan keyframe istenmesi gerektiginde true —
  /// controller istegi kendisi gonderemez (rust api cagrisi UI katmaninda);
  /// tek seferlik bayrak: okuyan taraf [consumeKeyframeRequest] ile siler.
  bool _keyframeRequestPending = false;

  /// Fresh decoder durumu — oturum acilisinda cagrilir (ya da hic cagrilmaz,
  /// baslangic durumu zaten keyframe bekliyor).
  bool get needsKeyframe => _needsKeyframe;

  /// Wire frame icin forward/drop karari uretir.
  ///
  /// [keyframe] wire metadata'si — host'un bit'e yazdigi deger; NAL turune
  /// guvenmeye tercih edilir cunku windows host annexb->avcc donusumunde
  /// keyframe bayragini encoder metadata'sindan tasir (dogru kaynak).
  FrameDecision decide(Uint8List data, {required bool keyframe}) {
    // Protokol gozetimi: wire standardi length-prefixed; annexb ya da cozulemez
    // frame decode pipeline'ina girmez.
    if (detectHevcFormat(data) != HevcWireFormat.lengthPrefixed) {
      droppedFormat++;
      return const FrameDecision.drop('format');
    }
    final nals = splitLengthPrefixed(data);
    if (nals.isEmpty) {
      droppedFormat++;
      return const FrameDecision.drop('empty');
    }

    if (_recovery) {
      if (!keyframe) {
        droppedRecovery++;
        return const FrameDecision.drop('recovery');
      }
      // Recovery keyframe'i: set degisse de degismese de fresh decoder
      // keyframe istiyor — mevcut setlerle devam edilebilir, hash kontrolu
      // asagida normal akista yapilir.
      _recovery = false;
    }

    if (!keyframe) {
      if (_needsKeyframe) {
        droppedGate++;
        return const FrameDecision.drop('gate');
      }
      forwarded++;
      return const FrameDecision.forward();
    }

    // Keyframe: parametre seti degisim kontrolu — yalniz byte-esitlik
    // hash'i degisirse reconfigure. Set cikmazsa (anormal keyframe)
    // mevcut konfigurasyonla devam; hic konfigurasyon yoksa zaten decode
    // edilemez, yine de iletilir — native taraf drops sayacina isler.
    var reconfigure = false;
    final sets = extractParameterSets(data, nals);
    if (sets != null) {
      final hash = sets.hash;
      if (hash != _appliedParamSetHash) {
        _appliedParamSetHash = hash;
        reconfigures++;
        reconfigure = true;
      }
    }
    _needsKeyframe = false;
    forwarded++;
    keyframesForwarded++;
    return FrameDecision.forward(reconfigure: reconfigure);
  }

  /// Sikisma (platform channel backpressure) ya da native decoder hatasi
  /// sonrasi recovery moduna gir: ilk keyframe'e kadar her sey dusurulur.
  /// Host'a keyframe istegi icin tek seferlik bayrak birakir.
  ///
  /// Zaten recovery'deyken tekrar cagirmak hatayi buyutmez ama bayragi
  /// yenilemez — ilk keyframe zaten yolda.
  void enterRecovery() {
    if (_recovery) return;
    _recovery = true;
    // Keyframe gate'i de kapanir: recovery keyframe'i gelse dahi fresh
    // decoder varsayimi dogru degil — session reconfigure edilmemis olabilir.
    // Ancak recovery keyframe'i her halukarda decode edilebilir ilk frame'dir;
    // gate'i kapatmaya gerek yok cunku keyframe gate'i zaten keyframe'de aciliyor.
    _keyframeRequestPending = true;
  }

  /// Bekleyen keyframe istegi bayragini okuyup siler — UI katmani true ise
  /// rust api uzerinden host'a CONTROL_REQUEST_KEYFRAME gonderir.
  bool consumeKeyframeRequest() {
    final pending = _keyframeRequestPending;
    _keyframeRequestPending = false;
    return pending;
  }

  /// Oturum kapanisi/yeniden baglanti: fresh decoder her zaman keyframe ister.
  void reset() {
    _appliedParamSetHash = null;
    _needsKeyframe = true;
    _recovery = false;
    _keyframeRequestPending = false;
    forwarded = 0;
    droppedGate = 0;
    droppedRecovery = 0;
    droppedFormat = 0;
    reconfigures = 0;
    keyframesForwarded = 0;
  }
}

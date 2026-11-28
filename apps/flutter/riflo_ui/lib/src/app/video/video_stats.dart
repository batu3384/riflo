// Native decode pipeline'indan donen kumulatif sayaclar + turev metrikler.
//
// Native taraf yalniz monoton artan sayaclar ve ortalamalar raporlar;
// fps gibi oranlar burada, enjekte edilebilir saat uzerinden hesaplanir —
// boylece oran mantigi birim test edilebilir.

/// Native'den gelen kumulatif decode istatistikleri (method channel map'i).
class DecodeCounters {
  const DecodeCounters({
    required this.decoded,
    required this.issued,
    required this.dropped,
    required this.configures,
    required this.inFlight,
    required this.avgLatencyUs,
    required this.width,
    required this.height,
  });

  /// MethodChannel cevap map'inden cozer — eksik anahtarlar sifir sayilir
  /// (eski native implementasyonla geriye uyum).
  factory DecodeCounters.fromMap(Map<dynamic, dynamic> map) {
    int asInt(Object? v) => (v as num?)?.toInt() ?? 0;
    return DecodeCounters(
      decoded: asInt(map['decoded']),
      issued: asInt(map['issued']),
      dropped: asInt(map['drops']),
      configures: asInt(map['configures']),
      inFlight: asInt(map['inFlight']),
      avgLatencyUs: asInt(map['avgLatencyUs']),
      width: asInt(map['width']),
      height: asInt(map['height']),
    );
  }

  final int decoded;
  final int issued;
  final int dropped;
  final int configures;

  /// Decode'a verilmis ama ciktisi henuz gelmemis frame sayisi — decoder
  /// queue derinligi. Sustained > 2-3 decoder'in yetisemedigini gosterir.
  final int inFlight;

  /// Decode-issue -> output-callback ortalama gecikme (mikrosaniye, EMA).
  final int avgLatencyUs;
  final int width;
  final int height;
}

/// Kumulatif sayaclardan oran tureten ornekleyici. Duzenli araliklarla
/// [sample] cagirilir; fps onceki ornekten bu yana decode edilen frame /
/// gecen gercek zaman.
class StatsSampler {
  StatsSampler({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  int _lastDecoded = -1;
  DateTime? _lastTime;

  double decodeFps = 0;
  DecodeCounters? latest;

  /// Yeni sayaclari isler. ilk ornekte fps 0 (referans yok).
  void sample(DecodeCounters counters) {
    final now = _clock();
    final previousTime = _lastTime;
    final previousDecoded = _lastDecoded;
    if (previousTime != null && previousDecoded >= 0) {
      final elapsedUs = now.difference(previousTime).inMicroseconds;
      if (elapsedUs > 0) {
        final frames = counters.decoded - previousDecoded;
        decodeFps = frames * 1e6 / elapsedUs;
      }
    }
    _lastDecoded = counters.decoded;
    _lastTime = now;
    latest = counters;
  }

  void reset() {
    _lastDecoded = -1;
    _lastTime = null;
    decodeFps = 0;
    latest = null;
  }
}

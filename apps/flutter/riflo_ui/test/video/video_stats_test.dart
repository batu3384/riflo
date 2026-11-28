import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/video/video_stats.dart';

DecodeCounters counters({
  int decoded = 0,
  int issued = 0,
  int dropped = 0,
  int configures = 0,
  int inFlight = 0,
  int avgLatencyUs = 0,
  int width = 0,
  int height = 0,
}) =>
    DecodeCounters(
      decoded: decoded,
      issued: issued,
      dropped: dropped,
      configures: configures,
      inFlight: inFlight,
      avgLatencyUs: avgLatencyUs,
      width: width,
      height: height,
    );

void main() {
  group('DecodeCounters.fromMap', () {
    test('tam map cozumlenir', () {
      final c = DecodeCounters.fromMap({
        'decoded': 100,
        'issued': 105,
        'drops': 3,
        'configures': 1,
        'inFlight': 2,
        'avgLatencyUs': 1400,
        'width': 1920,
        'height': 1080,
      });
      expect(c.decoded, 100);
      expect(c.inFlight, 2);
      expect(c.avgLatencyUs, 1400);
      expect(c.width, 1920);
    });

    test('eksik anahtarlar sifir — geriye uyum', () {
      final c = DecodeCounters.fromMap({'decoded': 5});
      expect(c.decoded, 5);
      expect(c.inFlight, 0);
      expect(c.width, 0);
    });
  });

  group('StatsSampler', () {
    test('ilk ornek fps 0 — referans yok', () {
      var now = DateTime.fromMillisecondsSinceEpoch(0);
      final sampler = StatsSampler(clock: () => now);
      sampler.sample(counters(decoded: 10));
      expect(sampler.decodeFps, 0);
    });

    test('1 saniyede 60 frame — fps 60', () {
      var now = DateTime.fromMillisecondsSinceEpoch(0);
      final sampler = StatsSampler(clock: () => now);
      sampler.sample(counters(decoded: 100));
      now = now.add(const Duration(seconds: 1));
      sampler.sample(counters(decoded: 160));
      expect(sampler.decodeFps, closeTo(60, 0.001));
    });

    test('yarim saniyede 30 frame — fps 60', () {
      var now = DateTime.fromMillisecondsSinceEpoch(0);
      final sampler = StatsSampler(clock: () => now);
      sampler.sample(counters(decoded: 0));
      now = now.add(const Duration(milliseconds: 500));
      sampler.sample(counters(decoded: 30));
      expect(sampler.decodeFps, closeTo(60, 0.001));
    });

    test('stall — frame gelmezse fps 0 duser', () {
      var now = DateTime.fromMillisecondsSinceEpoch(0);
      final sampler = StatsSampler(clock: () => now);
      sampler.sample(counters(decoded: 50));
      now = now.add(const Duration(seconds: 1));
      sampler.sample(counters(decoded: 110));
      expect(sampler.decodeFps, closeTo(60, 0.001));
      now = now.add(const Duration(seconds: 1));
      sampler.sample(counters(decoded: 110)); // artis yok
      expect(sampler.decodeFps, 0);
    });

    test('latest son sayaclari tutar', () {
      final sampler = StatsSampler();
      sampler.sample(counters(decoded: 7, width: 1280));
      expect(sampler.latest!.decoded, 7);
      expect(sampler.latest!.width, 1280);
    });

    test('reset referanslari sifirlar', () {
      var now = DateTime.fromMillisecondsSinceEpoch(0);
      final sampler = StatsSampler(clock: () => now);
      sampler.sample(counters(decoded: 100));
      sampler.reset();
      expect(sampler.decodeFps, 0);
      expect(sampler.latest, isNull);
      // reset sonrasi ilk ornek yine referanssiz — fps scram yok
      now = now.add(const Duration(seconds: 1));
      sampler.sample(counters(decoded: 500));
      expect(sampler.decodeFps, 0);
    });
  });
}

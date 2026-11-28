import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/video/video_geometry.dart';

void main() {
  group('fitContain', () {
    test('genis video dikey letterbox — yatay tam, dikey ortali', () {
      // 1280x720 video, 1000x1000 kare surface: genislik sinirlayici
      final rect = fitContain(
        videoWidth: 1280,
        videoHeight: 720,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      expect(rect.width, 1000);
      expect(rect.height, closeTo(562.5, 0.01));
      expect(rect.left, 0);
      expect(rect.top, closeTo(218.75, 0.01));
    });

    test('dar video yatay letterbox — dikey tam, yatay ortali', () {
      // 720x1280 portre video, 1000x1000 surface: yukseklik sinirlayici
      final rect = fitContain(
        videoWidth: 720,
        videoHeight: 1280,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      expect(rect.height, 1000);
      expect(rect.width, closeTo(562.5, 0.01));
      expect(rect.left, closeTo(218.75, 0.01));
      expect(rect.top, 0);
    });

    test('ayni aspect — tam ortusme, letterbox yok', () {
      final rect = fitContain(
        videoWidth: 1920,
        videoHeight: 1080,
        surfaceWidth: 1280,
        surfaceHeight: 720,
      );
      expect(rect.width, 1280);
      expect(rect.height, 720);
      expect(rect.left, 0);
      expect(rect.top, 0);
    });

    test('sifir boyutlar bos rect — nan uretmez', () {
      expect(
        fitContain(videoWidth: 0, videoHeight: 720, surfaceWidth: 100, surfaceHeight: 100),
        Rect.zero,
      );
      expect(
        fitContain(videoWidth: 100, videoHeight: 100, surfaceWidth: 0, surfaceHeight: 100),
        Rect.zero,
      );
    });
  });

  group('surfaceToVideo', () {
    test('merkez nokta video merkezine eslenir', () {
      final fitted = fitContain(
        videoWidth: 1280,
        videoHeight: 720,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      final video = surfaceToVideo(
        const Offset(500, 500),
        fitted,
        1280,
        720,
      );
      expect(video, isNotNull);
      expect(video!.dx, closeTo(640, 1));
      expect(video.dy, closeTo(360, 1));
    });

    test('letterbox cubugu null — input hosta gitmez', () {
      final fitted = fitContain(
        videoWidth: 1280,
        videoHeight: 720,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      // ust letterbox cubugu: top 218.75 oncesi
      expect(surfaceToVideo(const Offset(500, 100), fitted, 1280, 720), isNull);
      // alt cubuk
      expect(surfaceToVideo(const Offset(500, 900), fitted, 1280, 720), isNull);
    });

    test('sol ust kose (0,0) civari', () {
      final fitted = fitContain(
        videoWidth: 1280,
        videoHeight: 720,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      final video = surfaceToVideo(
        Offset(fitted.left + 1, fitted.top + 1),
        fitted,
        1280,
        720,
      );
      expect(video!.dx, lessThan(3));
      expect(video.dy, lessThan(3));
    });

    test('sag alt kose video sinirini asmaz — clamp', () {
      final fitted = fitContain(
        videoWidth: 1280,
        videoHeight: 720,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      final video = surfaceToVideo(
        Offset(fitted.right - 0.5, fitted.bottom - 0.5),
        fitted,
        1280,
        720,
      );
      expect(video!.dx, lessThan(1280));
      expect(video.dy, lessThan(720));
    });

    test('yatay letterbox durumu — portre video dikey cubuklar', () {
      final fitted = fitContain(
        videoWidth: 720,
        videoHeight: 1280,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      // sol cubuk
      expect(surfaceToVideo(const Offset(50, 500), fitted, 720, 1280), isNull);
      // iceride
      expect(surfaceToVideo(const Offset(500, 500), fitted, 720, 1280), isNotNull);
    });
  });
}

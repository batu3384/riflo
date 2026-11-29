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
        fitContain(
          videoWidth: 0,
          videoHeight: 720,
          surfaceWidth: 100,
          surfaceHeight: 100,
        ),
        Rect.zero,
      );
      expect(
        fitContain(
          videoWidth: 100,
          videoHeight: 100,
          surfaceWidth: 0,
          surfaceHeight: 100,
        ),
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
      final video = surfaceToVideo(const Offset(500, 500), fitted, 1280, 720);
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
      expect(
        surfaceToVideo(const Offset(500, 500), fitted, 720, 1280),
        isNotNull,
      );
    });
  });

  group('VideoViewportController modlari', () {
    VideoViewportController controller() {
      return VideoViewportController()..updateGeometry(
        videoSize: const Size(1920, 1080),
        surfaceSize: const Size(1000, 1000),
      );
    }

    test('fit varsayilan: aspect korunur, letterbox ortali ve pan yok', () {
      final viewport = controller();
      final rect = viewport.transform.videoRect;
      expect(rect.width, 1000);
      expect(rect.height, closeTo(562.5, 0.01));
      expect(rect.left, closeTo(0, 0.0001));
      expect(rect.top, closeTo(218.75, 0.01));
      expect(viewport.canPan, isFalse);
    });

    test('actual %100: video pikseli logical piksele birebir oturur', () {
      final viewport = controller()..setMode(VideoViewportMode.actual);
      final rect = viewport.transform.videoRect;
      expect(rect.width, 1920);
      expect(rect.height, 1080);
      expect(rect.left, -460);
      expect(rect.top, -40);
      expect(viewport.transform.scaleX, 1);
      expect(viewport.transform.scaleY, 1);
      expect(viewport.canPan, isTrue);
    });

    test('stretch: surface tam dolar, x/y olcekleri bilerek non-uniform', () {
      final viewport = controller()..setMode(VideoViewportMode.stretch);
      final rect = viewport.transform.videoRect;
      expect(rect.left, closeTo(0, 0.0001));
      expect(rect.top, closeTo(0, 0.0001));
      expect(rect.width, closeTo(1000, 0.0001));
      expect(rect.height, closeTo(1000, 0.0001));
      expect(viewport.transform.scaleX, closeTo(1000 / 1920, 0.0001));
      expect(viewport.transform.scaleY, closeTo(1000 / 1080, 0.0001));
      final stretched = viewport.transform.surfaceToUnit(
        const Offset(250, 750),
      );
      expect(stretched!.dx, closeTo(0.25, 0.0001));
      expect(stretched.dy, closeTo(0.75, 0.0001));
    });

    test('mode secimi zoom ve pani kanonik baslangica resetler', () {
      final viewport = controller()
        ..setMode(VideoViewportMode.actual)
        ..zoomAt(2, const Offset(500, 500))
        ..panBy(const Offset(100, 50));
      expect(viewport.zoom, isNot(1));
      viewport.setMode(VideoViewportMode.fit);
      expect(viewport.zoom, 1);
      expect(viewport.pan, Offset.zero);
      expect(viewport.transform.videoRect.top, closeTo(218.75, 0.01));
    });
  });

  group('VideoViewportController zoom/pan', () {
    test('focal-point zoom merkezi video merkezinde sabit tutar', () {
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 1000),
        );
      viewport.zoomAt(2, const Offset(500, 500));
      expect(viewport.zoom, 2);
      final rect = viewport.transform.videoRect;
      expect(rect.width, 2000);
      expect(rect.height, 1125);
      expect(rect.center.dx, closeTo(500, 0.0001));
      expect(rect.center.dy, closeTo(500, 0.0001));
      final centered = viewport.transform.surfaceToUnit(const Offset(500, 500));
      expect(centered!.dx, closeTo(0.5, 0.0001));
      expect(centered.dy, closeTo(0.5, 0.0001));
    });

    test('zoom sinirlari clamp edilir ve gecersiz faktor yutulur', () {
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 1000),
        );
      viewport.zoomAt(1000, const Offset(500, 500));
      expect(viewport.zoom, VideoViewportController.maxZoom);
      viewport.zoomAt(0, const Offset(500, 500));
      expect(viewport.zoom, VideoViewportController.maxZoom);
      viewport.zoomAt(0.000001, const Offset(500, 500));
      expect(viewport.zoom, VideoViewportController.minZoom);
    });

    test('pan bos siyah alan acmayacak sinirlarda clamp edilir', () {
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 700),
        )
        ..setMode(VideoViewportMode.actual);
      viewport.panBy(const Offset(10000, 10000));
      expect(viewport.transform.videoRect.topLeft, Offset.zero);
      viewport.panBy(const Offset(-20000, -20000));
      expect(viewport.transform.videoRect.left, -920);
      expect(viewport.transform.videoRect.top, -380);
    });

    test('surface/video geometry degisiminde pan yeniden clamp edilir', () {
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 700),
        )
        ..setMode(VideoViewportMode.actual);
      viewport.panBy(const Offset(460, 190));
      expect(viewport.transform.videoRect.topLeft, Offset.zero);
      viewport.updateGeometry(
        videoSize: const Size(1920, 1080),
        surfaceSize: const Size(3000, 2000),
      );
      expect(viewport.canPan, isFalse);
      expect(viewport.pan, Offset.zero);
      expect(viewport.transform.videoRect.left, 540);
      expect(viewport.transform.videoRect.top, 460);
    });

    test('surfaceToUnit hover/drag sozlesmesi: disari null, clamp edge', () {
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 1000),
        );
      final transform = viewport.transform;
      expect(transform.surfaceToUnit(const Offset(500, 50)), isNull);
      final clamped = transform.surfaceToUnit(
        const Offset(500, 50),
        clampToEdges: true,
      );
      expect(clamped!.dx, closeTo(0.5, 0.0001));
      expect(clamped.dy, closeTo(0, 0.0001));
    });

    test('zoomFactorForScrollDelta yonu: yukari zoom-in, asagi zoom-out', () {
      expect(zoomFactorForScrollDelta(-100), greaterThan(1));
      expect(zoomFactorForScrollDelta(100), lessThan(1));
      expect(zoomFactorForScrollDelta(0), 1);
    });
  });
}

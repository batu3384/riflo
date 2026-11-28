// Faz 2 dilim 1 — theme token dogrulama testleri.
// Onceki frb-template counter testi spike pivot'unda gecersiz kaldi (MyApp
// artik yok); yerine token-exactness testleri yazildi.

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:riflo_ui/src/theme/riflo_theme.dart';
import 'package:riflo_ui/src/theme/theme_showcase.dart';

void main() {
  group('renk tokenlari — SwiftUI birebir donusum', () {
    // Donusum kurali: (v * 255).round() per kanal. Kaynak degerler
    // Theme.swift:9-13, MainWindow.swift sidebar.
    test('marka renkleri hex-exact', () {
      expect(RifloColors.accent, const Color(0xFF2EA8FF)); // rgb(0.18, 0.66, 1.0)
      expect(RifloColors.cyan, const Color(0xFF40DBF2)); // rgb(0.25, 0.86, 0.95)
      expect(RifloColors.online, const Color(0xFF3DDB85)); // rgb(0.24, 0.86, 0.52)
      expect(RifloColors.warning, const Color(0xFFFFB240)); // rgb(1.0, 0.70, 0.25)
      expect(RifloColors.danger, const Color(0xFFFF5C5C)); // rgb(1.0, 0.36, 0.36)
    });

    test('kaynak double degerlerden donusum dogrulamasi', () {
      int ch(double v) => (v * 255).round();
      // accent
      expect(RifloColors.accent.r255, ch(0.18));
      expect(RifloColors.accent.g255, ch(0.66));
      expect(RifloColors.accent.b255, ch(1.0));
      // sidebar tabani rgb(0.07, 0.09, 0.12)
      expect(RifloColors.sidebarBase.r255, ch(0.07));
      expect(RifloColors.sidebarBase.g255, ch(0.09));
      expect(RifloColors.sidebarBase.b255, ch(0.12));
    });

    test('mesh gri duraklari (white 0.07/0.06/0.05)', () {
      int gray(double w) => (w * 255).round();
      expect(RifloColors.meshGrayHigh.r255, gray(0.07));
      expect(RifloColors.meshGrayMid.r255, gray(0.06));
      expect(RifloColors.meshGrayLow.r255, gray(0.05));
    });
  });

  group('tipografi — macOS ramp', () {
    test('semantic boyutlar', () {
      expect(RifloTypography.pageTitle.fontSize, 40);
      expect(RifloTypography.sheetTitle.fontSize, 17);
      expect(RifloTypography.sectionHeader.fontSize, 15);
      expect(RifloTypography.headline.fontSize, 13);
      expect(RifloTypography.body.fontSize, 13);
      expect(RifloTypography.callout.fontSize, 12);
      expect(RifloTypography.subheadline.fontSize, 11);
      expect(RifloTypography.caption.fontSize, 10);
    });

    test('agirliklar', () {
      expect(RifloTypography.pageTitle.fontWeight, FontWeight.w700);
      expect(RifloTypography.headline.fontWeight, FontWeight.w700);
      expect(RifloTypography.body.fontWeight, FontWeight.w400);
      expect(RifloTypography.captionSemibold.fontWeight, FontWeight.w600);
    });

    test('font ailesi Inter', () {
      expect(RifloTypography.body.fontFamily, 'Inter');
    });
  });

  group('mesh gradient painter', () {
    test('software canvas\'ta cizim hatasiz', () {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      MeshGradientPainter(time: 0).paint(canvas, const Size(800, 600));
      MeshGradientPainter(time: 5.3).paint(canvas, const Size(800, 600));
      expect(() => recorder.endRecording(), returnsNormally);
    });

    test('shouldRepaint zamana bagli', () {
      final a = MeshGradientPainter(time: 1);
      expect(a.shouldRepaint(MeshGradientPainter(time: 2)), isTrue);
      expect(a.shouldRepaint(MeshGradientPainter(time: 1)), isFalse);
    });

    testWidgets('render ciktisi piksel duzeyinde dogru — kose grisi ve glow solunumu', (tester) async {
      // toImage future'lari fake-async zone'da cozulmez — runAsync gerekli.
      await tester.runAsync(() async {
        Future<List<int>> pixelAt(double t, int x, int y) async {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          MeshGradientPainter(time: t).paint(canvas, const Size(200, 100));
          final image = await recorder.endRecording().toImage(200, 100);
          final data = await image.toByteData();
          final offset = (y * 200 + x) * 4;
          return [
            data!.getUint8(offset),
            data.getUint8(offset + 1),
            data.getUint8(offset + 2),
          ];
        }

        // Sol ust kose (t=0): kontrol noktasi white 0.07 → ~18; mesh tum
        // renkler koyu gri/lacivert, kosede gri baskin (r≈g≈b).
        final corner = await pixelAt(0, 2, 2);
        expect(corner[0], closeTo(18, 6), reason: 'kose r ≈ white 0.07');
        expect((corner[0] - corner[1]).abs(), lessThanOrEqualTo(3), reason: 'kose gri — r≈g');
        expect((corner[1] - corner[2]).abs(), lessThanOrEqualTo(6), reason: 'kose gri — g≈b');

        // glow solunumu: ust-orta bolge mavi kanali glow=1'de (t≈20.42)
        // glow=0'a (t≈61.26) gore daha parlak. Teorik delta: ornekleme noktasi
        // (u=0.5, v=0.15) icin ust-orta kontrol noktasi Bezier agirligi
        // B0(0.15)*B1(0.5) = 0.7225*0.5 = 0.361; mavi glow katsayisi 0.08 →
        // 0.361 * 0.08 * 255 ≈ 7.4. Olcum interpolasyon+drift bozulmasiyla ~7.
        final glowHigh = await pixelAt(20.420352248333657, 100, 15);
        final glowLow = await pixelAt(61.261056745000964, 100, 15);
        expect(glowHigh[2] - glowLow[2], closeTo(7.4, 2.5), reason: 'glow mavi kanal solunumu');
      });
    });

    test('CPU maliyeti 60fps butcesinin icinde', () {
      // Vertex uretimi + paint kaydi (GPU raster haric). 625 vertex/frame;
      // cok gevsek ust sinir — patolojik regression yakalama amacli.
      const size = Size(1600, 1000);
      for (var i = 0; i < 20; i++) {
        final rec = ui.PictureRecorder();
        MeshGradientPainter(time: i / 60).paint(Canvas(rec), size);
        rec.endRecording();
      }
      final sw = Stopwatch()..start();
      const frames = 300;
      for (var i = 0; i < frames; i++) {
        final rec = ui.PictureRecorder();
        MeshGradientPainter(time: i / 60).paint(Canvas(rec), size);
        rec.endRecording();
      }
      sw.stop();
      final perFrame = sw.elapsedMicroseconds / frames;
      // ignore: avoid_print
      print('mesh paint CPU: ${perFrame.toStringAsFixed(1)} us/frame');
      expect(perFrame, lessThan(4000), reason: '60fps butcesi 16666us — mesh bunun kucuk bir kesri olmali');
    });
  });

  group('glass widget smoke', () {
    testWidgets('GlassCard + GlassChip render', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: [
              const AmbientMeshBackground(animate: false),
              Center(
                child: GlassCard(
                  padding: const EdgeInsets.all(14),
                  child: const GlassChip(text: 'Çevrimiçi', tint: RifloColors.online),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Çevrimiçi'), findsOneWidget);
    });

    testWidgets('ThemeShowcase tamamen render', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: ThemeShowcase()));
      await tester.pump();
      expect(find.text('Tema önizleme'), findsOneWidget);
      expect(find.text('accent'), findsOneWidget);
    });
  });
}

extension on Color {
  int get r255 => (r * 255).round();
  int get g255 => (g * 255).round();
  int get b255 => (b * 255).round();
}

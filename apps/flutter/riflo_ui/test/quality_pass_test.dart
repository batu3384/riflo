// Flutter shell quality pass testleri — bos-durum kapisi (radar min-duration),
// cam unutma onay dialogu, hover coverage, custom toggle, tarama
// mikro-gostergesi, caption strip gorunurluk kontrolu.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:riflo_ui/src/app/library_page.dart';
import 'package:riflo_ui/src/app/riflo_widgets.dart';
import 'package:riflo_ui/src/app/settings_page.dart';
import 'package:riflo_ui/src/app/window_chrome.dart';
import 'package:riflo_ui/src/data/device_directory.dart';
import 'package:riflo_ui/src/data/device_model.dart';
import 'package:riflo_ui/src/theme/riflo_theme.dart';

import 'app_shell_test.dart' show FakeBackend, id64, pumpShell;

Widget _gateHarness(bool empty) {
  return MaterialApp(
    home: Scaffold(
      body: EmptyStateGate(
        empty: empty,
        emptyChild: const Text('EMPTY-CHILD'),
        child: const Text('CONTENT-CHILD'),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EmptyStateGate — radar minimum gorunum suresi', () {
    testWidgets('icerik min sureden once gelirse crossfade icin bekler', (
      tester,
    ) async {
      await tester.pumpWidget(_gateHarness(true));
      await tester.pump();
      expect(find.text('EMPTY-CHILD'), findsOneWidget);

      // Icerik hemen gelir — bos durum 100ms'de flash'lanmamali.
      await tester.pumpWidget(_gateHarness(false));
      await tester.pump();
      expect(find.text('EMPTY-CHILD'), findsOneWidget);
      expect(find.text('CONTENT-CHILD'), findsNothing);

      // 900ms gecti — hala minVisible (1800ms) altinda.
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.text('EMPTY-CHILD'), findsOneWidget);
      expect(find.text('CONTENT-CHILD'), findsNothing);

      // 1800ms+ gecti — sayac gecisi tetikler, crossfade sonrasi icerik.
      await tester.pump(const Duration(milliseconds: 1000));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('CONTENT-CHILD'), findsOneWidget);
      expect(find.text('EMPTY-CHILD'), findsNothing);
    });

    testWidgets('icerik min sure dolduktan sonra gelirse hemen crossfade', (
      tester,
    ) async {
      await tester.pumpWidget(_gateHarness(true));
      await tester.pump();
      // Bos durum minVisible'i asana kadar icerik gelmez.
      await tester.pump(const Duration(milliseconds: 2000));
      expect(find.text('EMPTY-CHILD'), findsOneWidget);

      await tester.pumpWidget(_gateHarness(false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('CONTENT-CHILD'), findsOneWidget);
      expect(find.text('EMPTY-CHILD'), findsNothing);
    });

    testWidgets('hic bos acilmayan sayfada kapi devreye girmez — bekleme yok', (
      tester,
    ) async {
      await tester.pumpWidget(_gateHarness(false));
      await tester.pump();
      expect(find.text('CONTENT-CHILD'), findsOneWidget);
      expect(find.text('EMPTY-CHILD'), findsNothing);
    });

    testWidgets('icerik -> bos gecisi gecikmesiz yapilir', (tester) async {
      await tester.pumpWidget(_gateHarness(false));
      await tester.pump();
      await tester.pumpWidget(_gateHarness(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('EMPTY-CHILD'), findsOneWidget);
      expect(find.text('CONTENT-CHILD'), findsNothing);
    });
  });

  group('unutma onay dialogu — yikici aksiyon korumasi', () {
    testWidgets('settings forget oncesi cam onay dialogu; cancel no-op', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final backend = FakeBackend();
      final id = id64('e');
      backend.trusted[id] = TrustedPeerInfo(
        id: id,
        name: 'Studio Mac',
        pairedAtUnix: 1,
        lastUsedUnix: 0,
        revoked: false,
      );
      final directory = RifloDirectory(backend: backend, deviceName: 'Test');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: Scaffold(body: SettingsPage(directory: directory)),
        ),
      );
      await tester.pump();
      await directory.start();
      await tester.pump();

      // Satir scroll viewport disinda olabilir — once gorunur alana tasi.
      await tester.ensureVisible(find.text('Forget'));
      await tester.pump();
      await tester.tap(find.text('Forget'));
      await tester.pump(const Duration(milliseconds: 300));

      // Cam dialog — Material AlertDialog degil; oturum kapanisi uyari
      // mesajinda soylenir (settings varyanti).
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Forget this device?'), findsOneWidget);
      expect(find.textContaining('active session will close'), findsOneWidget);

      // Vazgec — trust kaydi korunur.
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(backend.trusted.containsKey(id), isTrue);
      directory.dispose();
    });

    testWidgets('settings forget onaylaninca backend forget cagrilir', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final backend = FakeBackend();
      final id = id64('e');
      backend.trusted[id] = TrustedPeerInfo(
        id: id,
        name: 'Studio Mac',
        pairedAtUnix: 1,
        lastUsedUnix: 0,
        revoked: false,
      );
      final directory = RifloDirectory(backend: backend, deviceName: 'Test');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: Scaffold(body: SettingsPage(directory: directory)),
        ),
      );
      await tester.pump();
      await directory.start();
      await tester.pump();

      await tester.ensureVisible(find.text('Forget'));
      await tester.pump();
      await tester.tap(find.text('Forget'));
      await tester.pump(const Duration(milliseconds: 300));
      // Dialog icindeki onay butonu — satirdakiyle ayni etiket; dialog'a scope.
      await tester.tap(
        find.descendant(of: find.byType(Dialog), matching: find.text('Forget')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(backend.trusted.containsKey(id), isFalse);
      directory.dispose();
    });

    testWidgets('library kart menusu forget cam onay dialogu acar', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final backend = FakeBackend();
      final id = id64('e');
      backend.trusted[id] = TrustedPeerInfo(
        id: id,
        name: 'Office Mac',
        pairedAtUnix: 1,
        lastUsedUnix: 0,
        revoked: false,
      );
      final directory = RifloDirectory(backend: backend, deviceName: 'Test');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: Scaffold(
            body: LibraryPage(directory: directory, onOpenDevice: (_) {}),
          ),
        ),
      );
      await tester.pump();
      await directory.start();
      await tester.pump();
      // Bos-durum kapisi: ilk frame'de cihaz listesi bos oldugu icin episode
      // baslar — icerik minVisible + crossfade sonrasi agacta.
      await tester.pump(const Duration(milliseconds: 2100));

      // Popup menu giris animasyonu boyunca item'lar IgnorePointer altinda;
      // animasyon tamamen bitmeden tap islenmez — bir frame + 500ms kanitli
      // zamanlama.
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Forget device'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Forget this device?'), findsOneWidget);
      // library varyanti oturum kapanisindan bahsetmez.
      expect(find.textContaining('active session will close'), findsNothing);

      await tester.tap(
        find.descendant(of: find.byType(Dialog), matching: find.text('Forget')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(backend.trusted.containsKey(id), isFalse);
      directory.dispose();
    });
  });

  group('hover coverage', () {
    Future<TestGesture> hoverOver(
      WidgetTester tester,
      Finder target,
    ) async {
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      return gesture;
    }

    testWidgets('RifloButton hover dolguyu aydinlatir ve geri doner', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: Scaffold(
            body: Center(
              child: RifloButton(label: 'Test', onPressed: () {}),
            ),
          ),
        ),
      );
      Color buttonColor() {
        final container = tester.widget<Container>(
          find.descendant(
            of: find.byType(RifloButton),
            matching: find.byType(Container),
          ),
        );
        return (container.decoration! as ShapeDecoration).color!;
      }

      expect(buttonColor(), RifloColors.inputFill);
      final gesture = await hoverOver(tester, find.byType(RifloButton));
      expect(buttonColor(), const Color(0x24FFFFFF));
      // Hover cikisi — dolgu idle rengine geri doner.
      await gesture.moveTo(Offset.zero);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(buttonColor(), RifloColors.inputFill);
    });

    testWidgets('NearbyPill hover cam dolguyu guclendirir', (tester) async {
      final device = RifloDevice(
        id: 'peer',
        name: 'Office Mac',
        platform: DevicePlatform.mac,
        isPaired: false,
        addresses: const ['192.168.1.2:1'],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: Scaffold(
            body: Center(child: NearbyPill(device: device, onPressed: () {})),
          ),
        ),
      );
      Color surfaceFill() {
        final surface = tester.widget<GlassSurface>(
          find.descendant(
            of: find.byType(NearbyPill),
            matching: find.byType(GlassSurface),
          ),
        );
        return surface.fill!;
      }

      expect(surfaceFill(), RifloColors.glassFill);
      await hoverOver(tester, find.byType(NearbyPill));
      expect(surfaceFill(), RifloColors.glassFillStrong);
    });

    testWidgets('filtre chipleri kapali durumda da kapsul sinir tasir', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRifloTheme(),
          home: Scaffold(
            body: Center(child: FilterBar(selected: 'all', onChanged: (_) {})),
          ),
        ),
      );
      final surfaces = tester
          .widgetList<GlassSurface>(find.byType(GlassSurface))
          .toList();
      expect(surfaces, isNotEmpty);
      for (final surface in surfaces) {
        expect(
          surface.borderWidth,
          greaterThan(0),
          reason: 'ciplak-metin gorunumu yerine ince kapsul siniry',
        );
      }
    });
  });

  group('RifloToggle — custom switch', () {
    testWidgets('Transform.scale hack yok; tap state degistirir', (
      tester,
    ) async {
      var value = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: RifloToggle(value: true, onChanged: (v) => value = v),
            ),
          ),
        ),
      );
      expect(
        find.descendant(
          of: find.byType(RifloToggle),
          matching: find.byType(Transform),
        ),
        findsNothing,
      );
      // Aktif ray accent — yesil degil.
      final track = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(RifloToggle),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(
        (track.decoration! as ShapeDecoration).color,
        RifloColors.accent,
      );
      await tester.tap(find.byType(RifloToggle));
      expect(value, isFalse);
    });

    testWidgets('kapali durumda ray inputFill ve tap yok sayilmaz', (
      tester,
    ) async {
      var value = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: RifloToggle(value: false, onChanged: (v) => value = v),
            ),
          ),
        ),
      );
      final track = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(RifloToggle),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(
        (track.decoration! as ShapeDecoration).color,
        RifloColors.inputFill,
      );
      await tester.tap(find.byType(RifloToggle));
      expect(value, isTrue);
    });
  });

  group('tarama mikro-gostergesi', () {
    testWidgets('ilk-tarama penceresinde gorunur, sonra fade ile kaybolur', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final (directory, _) = await pumpShell(tester);
      double opacity() {
        final widget = tester.widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byType(ScanningPulse),
            matching: find.byType(AnimatedOpacity),
          ),
        );
        return widget.opacity;
      }
      expect(find.byType(ScanningPulse), findsOneWidget);
      expect(opacity(), 1);

      // scanWindow (4sn) bitiminde setState — fade tamamlaninca opacity 0.
      await tester.pump(const Duration(milliseconds: 4100));
      await tester.pump(const Duration(milliseconds: 300));
      expect(opacity(), 0);
      directory.dispose();
    });
  });

  group('caption strip gorunurluk kontrolu', () {
    testWidgets('visibility false iken strip ve padding kalkar', (
      tester,
    ) async {
      final visibility = ValueNotifier<bool>(true);
      const childKey = ValueKey('captioned-child');
      final controller = WindowsCaptionController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: WindowsCaptionOverlay(
            enabled: true,
            controller: controller,
            visibility: visibility,
            child: const ColoredBox(
              key: childKey,
              color: Colors.black,
              child: SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(WindowsCaptionStrip), findsOneWidget);
      expect(tester.getTopLeft(find.byKey(childKey)).dy, kWindowsCaptionHeight);

      visibility.value = false;
      await tester.pump();
      expect(find.byType(WindowsCaptionStrip), findsNothing);
      expect(tester.getTopLeft(find.byKey(childKey)).dy, 0);

      visibility.value = true;
      await tester.pump();
      expect(find.byType(WindowsCaptionStrip), findsOneWidget);
    });
  });
}

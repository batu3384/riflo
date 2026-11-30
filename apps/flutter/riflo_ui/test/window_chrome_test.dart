import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:riflo_ui/src/app/window_chrome.dart';
import 'package:riflo_ui/src/theme/riflo_theme.dart';

class RecordingCaptionController extends WindowsCaptionController {
  RecordingCaptionController() : super(attachToChannel: false);

  final List<String> calls = [];

  @override
  Future<void> minimize() async => calls.add('minimize');

  @override
  Future<void> maximizeOrRestore() async => calls.add('maximizeOrRestore');

  @override
  Future<void> close() async => calls.add('close');

  @override
  Future<void> startDrag() async => calls.add('startDrag');
}

Future<RecordingCaptionController> pumpCaptionStrip(WidgetTester tester) async {
  final controller = RecordingCaptionController();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: WindowsCaptionStrip(controller: controller)),
    ),
  );
  await tester.pump();
  return controller;
}

CustomPaint captionPaint(WidgetTester tester, Key key) {
  return tester.widget<CustomPaint>(
    find.descendant(of: find.byKey(key), matching: find.byType(CustomPaint)),
  );
}

void main() {
  testWidgets('overlay enabled iken child caption kadar asagi iner', (
    tester,
  ) async {
    final controller = RecordingCaptionController();
    const childKey = ValueKey('captioned-child');
    await tester.pumpWidget(
      MaterialApp(
        home: WindowsCaptionOverlay(
          enabled: true,
          controller: controller,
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
  });

  testWidgets('overlay disabled iken strip ve padding yok', (tester) async {
    const childKey = ValueKey('uncaptioned-child');
    await tester.pumpWidget(
      const MaterialApp(
        home: WindowsCaptionOverlay(
          enabled: false,
          child: ColoredBox(
            key: childKey,
            color: Colors.black,
            child: SizedBox.expand(),
          ),
        ),
      ),
    );
    expect(find.byType(WindowsCaptionStrip), findsNothing);
    expect(tester.getTopLeft(find.byKey(childKey)).dy, 0);
  });

  testWidgets('caption strip uc Windows kontrolunu dogru geometriyle cizer', (
    tester,
  ) async {
    await pumpCaptionStrip(tester);
    for (final key in [
      const ValueKey('windows-caption-minimize'),
      const ValueKey('windows-caption-maximize'),
      const ValueKey('windows-caption-close'),
    ]) {
      expect(find.byKey(key), findsOneWidget);
      expect(tester.getSize(find.byKey(key)).width, kWindowsCaptionButtonWidth);
      expect(tester.getSize(find.byKey(key)).height, kWindowsCaptionHeight);
    }
    expect(find.bySemanticsLabel('Minimize'), findsOneWidget);
    expect(find.bySemanticsLabel('Maximize'), findsOneWidget);
    expect(find.bySemanticsLabel('Close'), findsOneWidget);
  });

  testWidgets('native state close hover ve maximize/restore glyph ini surer', (
    tester,
  ) async {
    final controller = await pumpCaptionStrip(tester);
    final closePaint = captionPaint(
      tester,
      const ValueKey('windows-caption-close'),
    );
    expect(
      (closePaint.painter as WindowsCaptionGlyphPainter).color,
      RifloColors.textSecondary,
    );

    controller.debugSetState(hover: WindowsCaptionButton.close);
    await tester.pump();
    final hoveredPaint = captionPaint(
      tester,
      const ValueKey('windows-caption-close'),
    );
    expect(
      (hoveredPaint.painter as WindowsCaptionGlyphPainter).color,
      RifloColors.textBright,
    );

    final maximizePaint = captionPaint(
      tester,
      const ValueKey('windows-caption-maximize'),
    );
    expect(
      (maximizePaint.painter as WindowsCaptionGlyphPainter).glyph,
      WindowsCaptionGlyph.maximize,
    );
    controller.debugSetState(maximized: true);
    await tester.pump();
    final restorePaint = captionPaint(
      tester,
      const ValueKey('windows-caption-maximize'),
    );
    expect(
      (restorePaint.painter as WindowsCaptionGlyphPainter).glyph,
      WindowsCaptionGlyph.restore,
    );
    expect(find.bySemanticsLabel('Restore'), findsOneWidget);
  });

  testWidgets('fallback tap gesturelari controller komutlarina bagli', (
    tester,
  ) async {
    final controller = await pumpCaptionStrip(tester);
    await tester.tap(find.byKey(const ValueKey('windows-caption-minimize')));
    await tester.tap(find.byKey(const ValueKey('windows-caption-maximize')));
    await tester.tap(find.byKey(const ValueKey('windows-caption-close')));
    expect(controller.calls, ['minimize', 'maximizeOrRestore', 'close']);
  });

  testWidgets(
    'visibility toggle child subtreeyi unmount etmez (fullscreen revert regression)',
    (tester) async {
      // PC-kanitli bug: bare-child <-> Stack gecisi session page'i unmount
      // ediyor, dispose fullscreen exit cagirip pencereyi 10-40ms icinde
      // windowed'a dusuruyordu. Agac sekli artik sabit — child state korunur.
      final visibility = ValueNotifier<bool>(true);
      final states = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: WindowsCaptionOverlay(
            enabled: true,
            visibility: visibility,
            child: _LifecycleProbe(states: states),
          ),
        ),
      );
      expect(states, ['init']);
      visibility.value = false;
      await tester.pump();
      expect(states, ['init'], reason: 'hide must not dispose child');
      visibility.value = true;
      await tester.pump();
      expect(states, ['init'], reason: 'show must not remount child');
      // strip overlay visibility davranisi da dogru: gizliyken strip yok
      visibility.value = false;
      await tester.pump();
      expect(find.byType(WindowsCaptionStrip), findsNothing);
      visibility.value = true;
      await tester.pump();
      expect(find.byType(WindowsCaptionStrip), findsOneWidget);
    },
  );
}

class _LifecycleProbe extends StatefulWidget {
  const _LifecycleProbe({required this.states});

  final List<String> states;

  @override
  State<_LifecycleProbe> createState() => _LifecycleProbeState();
}

class _LifecycleProbeState extends State<_LifecycleProbe> {
  @override
  void initState() {
    super.initState();
    widget.states.add('init');
  }

  @override
  void dispose() {
    widget.states.add('dispose');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

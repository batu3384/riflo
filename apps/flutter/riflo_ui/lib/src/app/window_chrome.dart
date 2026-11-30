import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/riflo_theme.dart';
import 'riflo_strings.dart';

/// Windows caption strip geometrisi. Native runner bu degerleri MethodChannel
/// uzerinden alip physical hit-test rect'lerini DPI ile olceklendirir; iki
/// tarafin bagimsiz literal tanimlamamasi icin tek Dart kaynagi budur.
const double kWindowsCaptionHeight = 38;
const double kWindowsCaptionButtonWidth = 46;

bool isWindowsDesktop() {
  return !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
}

enum WindowsCaptionButton { none, minimize, maximize, close }

enum WindowsCaptionGlyph { minimize, maximize, restore, close }

@immutable
class WindowsCaptionState {
  const WindowsCaptionState({
    this.hover = WindowsCaptionButton.none,
    this.pressed = WindowsCaptionButton.none,
    this.maximized = false,
  });

  final WindowsCaptionButton hover;
  final WindowsCaptionButton pressed;
  final bool maximized;

  WindowsCaptionState copyWith({
    WindowsCaptionButton? hover,
    WindowsCaptionButton? pressed,
    bool? maximized,
  }) {
    return WindowsCaptionState(
      hover: hover ?? this.hover,
      pressed: pressed ?? this.pressed,
      maximized: maximized ?? this.maximized,
    );
  }
}

/// `riflo/window` native koprusu. Uretimde hover/press durumu Flutter pointer
/// event'lerinden degil parent HWND'in WM_NC* mesajlarindan gelir — ust strip
/// child hit-test'inde bilincli HTTRANSPARENT birakilir ki drag, resize ve
/// Win11 snap-layout tamamen Windows kurallariyla calissin.
class WindowsCaptionController extends ChangeNotifier {
  WindowsCaptionController({this._attachToChannel = true});

  static const MethodChannel channel = MethodChannel('riflo/window');

  final bool _attachToChannel;
  bool _started = false;
  WindowsCaptionState _state = const WindowsCaptionState();

  WindowsCaptionState get state => _state;

  Future<void> start() async {
    if (!_attachToChannel || _started) return;
    _started = true;
    channel.setMethodCallHandler(_handleNativeCall);
    try {
      final initial = await channel.invokeMethod<dynamic>(
        'configureCaption',
        const {
          'height': kWindowsCaptionHeight,
          'buttonWidth': kWindowsCaptionButtonWidth,
        },
      );
      if (initial is Map) _applyNativeMap(initial);
    } on Object catch (error) {
      // Native kanal yalnizca Windows runner'da var; macOS preview/test veya
      // erken shutdown sirasinda UI render'i kırılmamalı.
      debugPrint('windows caption configure failed: $error');
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'captionState' && call.arguments is Map) {
      _applyNativeMap(call.arguments as Map);
    }
    return null;
  }

  void _applyNativeMap(Map<dynamic, dynamic> map) {
    _state = WindowsCaptionState(
      hover: _parseButton(map['hover']),
      pressed: _parseButton(map['pressed']),
      maximized: map['maximized'] == true,
    );
    notifyListeners();
  }

  static WindowsCaptionButton _parseButton(Object? value) {
    return switch (value) {
      'minimize' => WindowsCaptionButton.minimize,
      'maximize' => WindowsCaptionButton.maximize,
      'close' => WindowsCaptionButton.close,
      _ => WindowsCaptionButton.none,
    };
  }

  Future<void> minimize() => _invoke('minimize');
  Future<void> maximizeOrRestore() => _invoke('maximizeOrRestore');
  Future<void> close() => _invoke('close');
  Future<void> startDrag() => _invoke('startDrag');

  Future<void> _invoke(String method) async {
    if (!_attachToChannel) return;
    try {
      await channel.invokeMethod<dynamic>(method);
    } on Object catch (error) {
      debugPrint('windows caption $method failed: $error');
    }
  }

  @visibleForTesting
  void debugSetState({
    WindowsCaptionButton? hover,
    WindowsCaptionButton? pressed,
    bool? maximized,
  }) {
    _state = _state.copyWith(
      hover: hover,
      pressed: pressed,
      maximized: maximized,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    if (_attachToChannel && _started) {
      channel.setMethodCallHandler(null);
    }
    super.dispose();
  }
}

/// Caption strip gorunurluk kontrolu — oturum tam-ekran (fullscreen) gibi
/// overlay modlari strip'i gizlemek icin `value = false` yapar, cikista
/// true'ya dondurur. `glassPopoverDepth` ile ayni paylasilan-notifier kalibi.
///
/// Sozlesme:
/// - Flutter tarafi: strip cizimi ve ust padding bu notifier'a baglidir;
///   false iken child tam yukseklikte render edilir.
/// - Native taraf: ust 38px'in HTTRANSPARENT caption hit-test bolgesi
///   runner'indadir (`riflo/window` kanali) — strip gizliyken native
///   davranisin da guncellenmesi runner implementasyonuna baglidir; bu
///   notifier yalniz Flutter render katmanini kontrol eder.
final ValueNotifier<bool> windowsCaptionStripVisible = ValueNotifier(true);

/// Child widget'in ustune 38 logical px Windows caption boslugu ekler ve
/// strip'i overlay cizer. Sidebar tam yukseklikte kalir; boylece macOS
/// reference'taki unified sidebar+content gorunumu korunur.
class WindowsCaptionOverlay extends StatelessWidget {
  const WindowsCaptionOverlay({
    super.key,
    required this.child,
    this.enabled,
    this.controller,
    this.stripColor = RifloColors.meshGrayLow,
    this.visibility,
  });

  final Widget child;

  /// Testler icin explicit override; production'da platformdan cozulur.
  final bool? enabled;
  final WindowsCaptionController? controller;

  /// Win32 runner gercek seffaflik saglamadigi icin strip, mesh'in statik
  /// alt-kose rengiyle tonally devam eder; oturum sayfasi siyah override eder.
  final Color stripColor;

  /// Strip gorunurluk kaynagi — null ise paylasilan
  /// [windowsCaptionStripVisible] kullanilir. Testler izole notifier
  /// enjekte edebilir.
  final ValueListenable<bool>? visibility;

  @override
  Widget build(BuildContext context) {
    final active = enabled ?? isWindowsDesktop();
    if (!active) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: visibility ?? windowsCaptionStripVisible,
      builder: (context, visible, _) {
        // Agac sekli visibility'den bagimsiz olarak AYNI kalir: bare-child ile
        // Stack>Padding>child arasinda gecis, Flutter element reconciliation'in
        // child subtree'yi unmount/mount etmesine yol aciyordu — session page
        // dispose'u fullscreen exit cagiriyor ve pencere 10-40ms icinde
        // windowed'a donuyordu (PC'de fs-debug log ile kanitli). Padding 0
        // olunca child tam yukseklige genisler; Positioned strip index 1'de
        // eklenip cikarilir — index 0'daki child element kimligi korunur.
        return Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: EdgeInsets.only(
                top: visible ? kWindowsCaptionHeight : 0,
              ),
              child: child,
            ),
            if (visible)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: kWindowsCaptionHeight,
                child: ColoredBox(
                  color: stripColor,
                  child: WindowsCaptionStrip(controller: controller),
                ),
              ),
          ],
        );
      },
    );
  }
}

class WindowsCaptionStrip extends StatefulWidget {
  const WindowsCaptionStrip({super.key, this.controller});

  final WindowsCaptionController? controller;

  @override
  State<WindowsCaptionStrip> createState() => _WindowsCaptionStripState();
}

class _WindowsCaptionStripState extends State<WindowsCaptionStrip> {
  late final WindowsCaptionController _controller =
      widget.controller ?? WindowsCaptionController();
  late final bool _ownsController = widget.controller == null;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.start());
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final state = _controller.state;
        return SizedBox(
          height: kWindowsCaptionHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: GestureDetector(
                  key: const ValueKey('windows-caption-drag'),
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) => unawaited(_controller.startDrag()),
                  onDoubleTap: () => unawaited(_controller.maximizeOrRestore()),
                  child: const SizedBox.expand(),
                ),
              ),
              CaptionButton(
                key: const ValueKey('windows-caption-minimize'),
                type: WindowsCaptionButton.minimize,
                glyph: WindowsCaptionGlyph.minimize,
                semanticLabel: S.minimize,
                hovered: state.hover == WindowsCaptionButton.minimize,
                pressed: state.pressed == WindowsCaptionButton.minimize,
                onPressed: () => unawaited(_controller.minimize()),
              ),
              CaptionButton(
                key: const ValueKey('windows-caption-maximize'),
                type: WindowsCaptionButton.maximize,
                glyph: state.maximized
                    ? WindowsCaptionGlyph.restore
                    : WindowsCaptionGlyph.maximize,
                semanticLabel: state.maximized ? S.restore : S.maximize,
                hovered: state.hover == WindowsCaptionButton.maximize,
                pressed: state.pressed == WindowsCaptionButton.maximize,
                onPressed: () => unawaited(_controller.maximizeOrRestore()),
              ),
              CaptionButton(
                key: const ValueKey('windows-caption-close'),
                type: WindowsCaptionButton.close,
                glyph: WindowsCaptionGlyph.close,
                semanticLabel: S.close,
                hovered: state.hover == WindowsCaptionButton.close,
                pressed: state.pressed == WindowsCaptionButton.close,
                onPressed: () => unawaited(_controller.close()),
              ),
            ],
          ),
        );
      },
    );
  }
}

class CaptionButton extends StatefulWidget {
  const CaptionButton({
    super.key,
    required this.type,
    required this.glyph,
    required this.semanticLabel,
    required this.hovered,
    required this.pressed,
    required this.onPressed,
  });

  final WindowsCaptionButton type;
  final WindowsCaptionGlyph glyph;
  final String semanticLabel;
  final bool hovered;
  final bool pressed;
  final VoidCallback onPressed;

  @override
  State<CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<CaptionButton> {
  bool _localHover = false;
  bool _localPressed = false;

  static const Color _closeHover = Color(0xFFE81123);
  static const Color _closePressed = Color(0xFFBF0F1C);

  @override
  Widget build(BuildContext context) {
    final hovered = _localHover || widget.hovered;
    final pressed = _localPressed || widget.pressed;
    final isClose = widget.type == WindowsCaptionButton.close;
    final background = isClose
        ? pressed
              ? _closePressed
              : hovered
              ? _closeHover
              : Colors.transparent
        : pressed
        ? RifloColors.glassFillStrong
        : hovered
        ? RifloColors.inputFill
        : Colors.transparent;
    final glyphColor = isClose && (hovered || pressed)
        ? RifloColors.textBright
        : hovered
        ? RifloColors.textBright
        : RifloColors.textSecondary;

    return MouseRegion(
      onEnter: (_) => setState(() => _localHover = true),
      onExit: (_) => setState(() {
        _localHover = false;
        _localPressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        onTapDown: (_) => setState(() => _localPressed = true),
        onTapUp: (_) => setState(() => _localPressed = false),
        onTapCancel: () => setState(() => _localPressed = false),
        child: Semantics(
          button: true,
          enabled: true,
          label: widget.semanticLabel,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            width: kWindowsCaptionButtonWidth,
            height: kWindowsCaptionHeight,
            color: background,
            child: CustomPaint(
              painter: WindowsCaptionGlyphPainter(
                glyph: widget.glyph,
                color: glyphColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Kucuk, ince Windows caption glyph'leri. Material ikon fontunun kalin ve
/// genis metric'leri yerine 1px stroke ile cizilir; macOS trafik-lambasi
/// taklidi degil platforma ait bir isarettir.
class WindowsCaptionGlyphPainter extends CustomPainter {
  const WindowsCaptionGlyphPainter({required this.glyph, required this.color});

  final WindowsCaptionGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.square;
    final center = size.center(Offset.zero);
    switch (glyph) {
      case WindowsCaptionGlyph.minimize:
        canvas.drawLine(
          Offset(center.dx - 5, center.dy),
          Offset(center.dx + 5, center.dy),
          paint,
        );
      case WindowsCaptionGlyph.maximize:
        canvas.drawRect(
          Rect.fromCenter(center: center, width: 10, height: 10),
          paint,
        );
      case WindowsCaptionGlyph.restore:
        canvas.drawRect(
          Rect.fromCenter(
            center: center.translate(1.7, -1.7),
            width: 8.5,
            height: 8.5,
          ),
          paint,
        );
        canvas.drawRect(
          Rect.fromCenter(
            center: center.translate(-1.7, 1.7),
            width: 8.5,
            height: 8.5,
          ),
          paint,
        );
      case WindowsCaptionGlyph.close:
        canvas.drawLine(
          center.translate(-4.8, -4.8),
          center.translate(4.8, 4.8),
          paint,
        );
        canvas.drawLine(
          center.translate(4.8, -4.8),
          center.translate(-4.8, 4.8),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(WindowsCaptionGlyphPainter oldDelegate) {
    return oldDelegate.glyph != glyph || oldDelegate.color != color;
  }
}

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../data/session_bridge.dart';

class CursorShape {
  const CursorShape({
    required this.hotspotX,
    required this.hotspotY,
    required this.width,
    required this.height,
    required this.rgba,
  });
  final int hotspotX;
  final int hotspotY;
  final int width;
  final int height;
  final Uint8List rgba;
}

/// Uzak cursor pozisyonu ve shape cache'i.
/// Apple parity:
/// - bitmapler hash ile cache'lenir; cache 16'i asarsa temizlenir
/// - bozuk dimension/rgba reddedilir ve onceki shape korunur
/// - bitmap yoksa fallback arrow gosterilir
class RemoteCursorController extends ChangeNotifier {
  final Map<int, CursorShape> _shapes = {};
  int _x = 0;
  int _y = 0;
  int? _shapeHash;
  bool _hasPosition = false;

  int get x => _x;
  int get y => _y;
  int? get shapeHash => _shapeHash;
  bool get hasPosition => _hasPosition;
  CursorShape? get shape => _shapeHash == null ? null : _shapes[_shapeHash];
  int get cacheSize => _shapes.length;

  void handle(SessionEvent event) {
    switch (event) {
      case CursorPositionEvent(:final x, :final y):
        _x = x.clamp(0, 65535);
        _y = y.clamp(0, 65535);
        _hasPosition = true;
      case CursorShapeEvent(:final hash):
        if (_shapes.containsKey(hash)) _shapeHash = hash;
      case CursorBitmapEvent(
        :final hash,
        :final hotspotX,
        :final hotspotY,
        :final width,
        :final height,
        :final rgba,
      ):
        final expected = width * height * 4;
        if (width <= 0 || height <= 0 || rgba.length != expected) return;
        if (_shapes.length >= 16) _shapes.clear();
        _shapes[hash] = CursorShape(
          hotspotX: hotspotX,
          hotspotY: hotspotY,
          width: width,
          height: height,
          rgba: Uint8List.fromList(rgba),
        );
        _shapeHash = hash;
      default:
        return;
    }
    notifyListeners();
  }

  /// Input ile ayni normalize wire koordinatini fit edilmis video rect'inin
  /// local surface noktasina donusturur. [fitted] video_geometry.fitContain
  /// ciktisidir; letterbox offseti rect'in left/top degerinde zaten tasinar.
  Offset normalizedPoint(Rect fitted) {
    return Offset(
      fitted.left + (_x / 65535.0) * fitted.width,
      fitted.top + (_y / 65535.0) * fitted.height,
    );
  }
}

/// Video ustunde uzak cursor. Texture'nin local koordinat alaninda cizilir;
/// hotspot resim koordinatina gore dengelenir. Fare olaylarini asla yutmaz.
class RemoteCursorOverlay extends StatefulWidget {
  const RemoteCursorOverlay({
    super.key,
    required this.controller,
    required this.width,
    required this.height,
  });

  final RemoteCursorController controller;
  final double width;
  final double height;

  @override
  State<RemoteCursorOverlay> createState() => _RemoteCursorOverlayState();
}

class _RemoteCursorOverlayState extends State<RemoteCursorOverlay> {
  final Map<int, ui.Image> _decoded = {};

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_decodeCurrent);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_decodeCurrent);
    super.dispose();
  }

  void _decodeCurrent() {
    final shape = widget.controller.shape;
    final hash = widget.controller.shapeHash;
    if (shape == null || hash == null || _decoded.containsKey(hash)) {
      if (mounted) setState(() {});
      return;
    }
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      shape.rgba,
      shape.width,
      shape.height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    unawaited(
      completer.future
          .then((image) {
            _decoded[hash] = image;
            if (mounted) setState(() {});
          })
          .catchError((_) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        if (!controller.hasPosition) return const SizedBox.shrink();
        final shape = controller.shape;
        final image = controller.shapeHash == null
            ? null
            : _decoded[controller.shapeHash];
        final width = shape?.width.toDouble() ?? 18;
        final height = shape?.height.toDouble() ?? 18;
        final hotspotX = shape?.hotspotX.toDouble() ?? 2;
        final hotspotY = shape?.hotspotY.toDouble() ?? 1;
        return Positioned(
          // CursorPosition normalize wire koordinatidir. Caller bu widget'i
          // fit edilmis video rect'e yerlestirdigi icin local eksen 0..width.
          left: (controller.x / 65535.0) * width - hotspotX,
          top: (controller.y / 65535.0) * height - hotspotY,
          width: width,
          height: height,
          child: IgnorePointer(
            child: image != null
                ? RawImage(image: image, width: width, height: height)
                : const Icon(
                    Icons.navigation,
                    size: 18,
                    color: Colors.white,
                    shadows: [Shadow(color: Colors.black54, blurRadius: 2)],
                  ),
          ),
        );
      },
    );
  }
}

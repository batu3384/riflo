import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'riflo_theme.dart';

/// Aurora/mesh arka plan — `Theme.swift` `AmbientBackground`'in birebir portu.
///
/// Apple tarafi SwiftUI `MeshGradient(width: 3, height: 3)` kullanir: 3x3 kontrol
/// noktasi + 9 renk, zamanla salinan drift/glow. Flutter'da built-in karsiligi
/// olmadigi icin kontrol mesh'i quadratic Bezier yuzeyi olarak evaluate edilip
/// `Vertices` ile cizilir — GPU vertex renklerini interpolasyonlar, 60fps'te bile
/// CPU maliyeti ihmal edilebilir (asagida not).
///
/// Birebir tasinan parametreler:
///   drift  = sin(t / 9)  * 0.08
///   drift2 = cos(t / 11) * 0.08
///   glow   = (sin(t / 13) + 1) / 2
/// noktalar (row-major, satir = v):
///   [0,0] [0.5+drift, 0] [1,0]
///   [0, 0.5-drift2] [0.5+drift2, 0.5+drift] [1, 0.5+drift2]
///   [0,1] [0.5-drift, 1] [1,1]
/// renkler (row-major): kose grileri white 0.07/0.06/0.05 + lacivert duraklar
/// (RifloColors mesh* sabitleri).
///
/// Bilinen yaklasim: SwiftUI mesh'in interpolasyon egrisi implementasyona ozel
/// (bicubic vari); burada quadratic Bezier yuzeyi kullanilir. Drift genligi
/// ±0.08 ve renkler koyu/dusuk kontrast oldugu icin gorsel fark algilanamaz.
/// Reduce-motion'da ve `animate: false`'ta Apple ile ayni sekilde t=0 karesi
/// sabit cizilir.
class AmbientMeshBackground extends StatefulWidget {
  const AmbientMeshBackground({super.key, this.animate = true});

  /// false ise drift dondurulur (t=0). true bile olsa sistem
  /// "animasyonlari azalt" aciksa sabit cizilir.
  final bool animate;

  @override
  State<AmbientMeshBackground> createState() => _AmbientMeshBackgroundState();
}

class _AmbientMeshBackgroundState extends State<AmbientMeshBackground>
    with SingleTickerProviderStateMixin {
  Ticker? _ticker;
  Duration _time = Duration.zero;
  bool _ticking = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(AmbientMeshBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate) _syncTicker();
  }

  void _syncTicker() {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final want = widget.animate && !reduced;
    if (want && !_ticking) {
      _ticker ??= createTicker((elapsed) {
        setState(() => _time = elapsed);
      });
      _ticker!.start();
      _ticking = true;
    } else if (!want && _ticking) {
      _ticker!.stop();
      _ticking = false;
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: MeshGradientPainter(
            time: _time.inMilliseconds / 1000.0,
          ),
        ),
      ),
    );
  }
}

/// 3x3 mesh'in painter'i. Disaridan da kullanilabilir (orn. static kare).
class MeshGradientPainter extends CustomPainter {
  MeshGradientPainter({required this.time})
      : _positions = Float32List(_vertexCount * 2),
        _colors = Int32List(_vertexCount),
        _indices = Uint16List(_cells * _cells * 6);

  /// Saniye cinsinden animasyon zamani (ReferenceDate degil, widget yasam suresi —
  /// drift fonksiyonlari periyodik sinusler oldugundan faz farki onemsiz).
  final double time;

  /// Parametrik cozunurluk: eksen basina hucre sayisi. 24 hucrede koyu mesh'te
  /// interpolasyon banding'i algilanmaz; 625 vertex/frame maliyeti ~onlarca us.
  static const int _cells = 24;
  static const int _vertexCount = (_cells + 1) * (_cells + 1);

  final Float32List _positions;
  final Int32List _colors;
  final Uint16List _indices;

  bool _indicesBuilt = false;

  // Quadratic Bernstein agirliklari.
  static double _b0(double t) => (1 - t) * (1 - t);
  static double _b1(double t) => 2 * t * (1 - t);
  static double _b2(double t) => t * t;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final t = time;
    final drift = math.sin(t / RifloMotion.meshDriftPeriodA) * RifloMotion.meshDriftAmplitude;
    final drift2 = math.cos(t / RifloMotion.meshDriftPeriodB) * RifloMotion.meshDriftAmplitude;
    final glow = (math.sin(t / RifloMotion.meshGlowPeriod) + 1) / 2;

    // Kontrol noktalari — row-major, row = v. SwiftUI ile birebir.
    final px = <double>[
      0, 0.5 + drift, 1,
      0, 0.5 + drift2, 1,
      0, 0.5 - drift, 1,
    ];
    final py = <double>[
      0, 0, 0,
      0.5 - drift2, 0.5 + drift, 0.5 + drift2,
      1, 1, 1,
    ];

    // Kontrol renkleri — kanal bazinda 0..1 double, row-major.
    final cr = <double>[
      0.07, RifloColors.meshTopBaseR + RifloColors.meshTopGlowR * glow, 0.07,
      0.04, 0.06, RifloColors.meshRightBaseR,
      0.05, 0.05, 0.05,
    ];
    final cg = <double>[
      0.07, RifloColors.meshTopBaseG + RifloColors.meshTopGlowG * glow, 0.07,
      0.10, 0.06, RifloColors.meshRightBaseG + RifloColors.meshRightGlowG * glow,
      0.05, 0.09, 0.05,
    ];
    final cb = <double>[
      0.07, RifloColors.meshTopBaseB + RifloColors.meshTopGlowB * glow, 0.07,
      0.16, 0.06, RifloColors.meshRightBaseB,
      0.05, 0.16, 0.05,
    ];

    if (!_indicesBuilt) {
      _buildIndices();
      _indicesBuilt = true;
    }

    // Bezier yuzeyi: S(u,v) = sum_j B_j(v) * sum_i B_i(u) * P[j*3+i]
    // Renkler ayni agirliklarla — SwiftUI mesh semantigi bu.
    var vi = 0;
    for (var jv = 0; jv <= _cells; jv++) {
      final v = jv / _cells;
      final bv0 = _b0(v), bv1 = _b1(v), bv2 = _b2(v);
      for (var iu = 0; iu <= _cells; iu++) {
        final u = iu / _cells;
        final bu0 = _b0(u), bu1 = _b1(u), bu2 = _b2(u);

        var x = 0.0, y = 0.0, r = 0.0, g = 0.0, b = 0.0;
        for (var row = 0; row < 3; row++) {
          final bv = row == 0 ? bv0 : (row == 1 ? bv1 : bv2);
          final base = row * 3;
          final w0 = bv * bu0, w1 = bv * bu1, w2 = bv * bu2;
          x += w0 * px[base] + w1 * px[base + 1] + w2 * px[base + 2];
          y += w0 * py[base] + w1 * py[base + 1] + w2 * py[base + 2];
          r += w0 * cr[base] + w1 * cr[base + 1] + w2 * cr[base + 2];
          g += w0 * cg[base] + w1 * cg[base + 1] + w2 * cg[base + 2];
          b += w0 * cb[base] + w1 * cb[base + 1] + w2 * cb[base + 2];
        }

        _positions[vi * 2] = x * size.width;
        _positions[vi * 2 + 1] = y * size.height;
        _colors[vi] = 0xFF000000 |
            ((r * 255).round() << 16) |
            ((g * 255).round() << 8) |
            (b * 255).round();
        vi++;
      }
    }

    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      _positions,
      colors: _colors,
      indices: _indices,
    );
    canvas.drawVertices(vertices, BlendMode.src, Paint());
  }

  void _buildIndices() {
    var ii = 0;
    final stride = _cells + 1;
    for (var y = 0; y < _cells; y++) {
      for (var x = 0; x < _cells; x++) {
        final topLeft = y * stride + x;
        final topRight = topLeft + 1;
        final bottomLeft = topLeft + stride;
        final bottomRight = bottomLeft + 1;
        _indices[ii++] = topLeft;
        _indices[ii++] = bottomLeft;
        _indices[ii++] = topRight;
        _indices[ii++] = topRight;
        _indices[ii++] = bottomLeft;
        _indices[ii++] = bottomRight;
      }
    }
  }

  @override
  bool shouldRepaint(MeshGradientPainter oldDelegate) => oldDelegate.time != time;

  @override
  bool shouldRebuildSemantics(MeshGradientPainter oldDelegate) => false;
}

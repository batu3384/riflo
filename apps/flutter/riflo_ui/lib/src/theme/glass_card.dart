import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'riflo_theme.dart';

/// Cam yuzey — SwiftUI `.glassEffect(.regular, in: shape)`'in Flutter karsiligi.
///
/// Apple'in "liquid glass" materyali numerik parametre expose etmedigi icin
/// optik degerler winapp webui'nin parity kabul gormus CSS'inden turetildi
/// (index.html `.glass`): blur sigma 24 + saturate 1.3, dolgu beyaz %6,
/// kenarlik beyaz %9 + ust ic highlight. CSS blur() parametresi Gaussian sigma
/// ile ayni oldugu icin Flutter sigma'sina dogrudan tasindi.
///
/// Katman sirasi (Apple ile ayni goruntu hiyerarsisi):
///   shadow (dis) → clip(squircle) → backdrop blur+saturate → transparan dolgu
///   → gradient kenarlik (ust acik, alt koyu — yukaridan gelen isik)
///
/// Kenarlik gradyani: webui `border white 0.09` + `inset 0 1px 0 white 0.06`
/// kombinasyonunun tek gecisli yaklasimi — ust 0.15, alt 0.05.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.shape,
    this.radius,
    this.tint,
    this.tintOpacity = RifloGlass.tintChip,
    this.blurSigma = RifloGlass.blurSigma,
    this.saturation = RifloGlass.saturation,
    this.fill,
    this.gradient,
    this.padding = EdgeInsets.zero,
    this.shadows = const [],
    this.borderWidth = 1,
    this.borderEmphasis = 1,
  });

  final Widget child;

  /// Tam shape kontrolu (orn. CircleBorder). Verilirse [radius] yoksayilir.
  final ShapeBorder? shape;

  /// Continuous-corner radius — [shape] null ise kullanilir.
  final double? radius;

  /// `.glassEffect(.regular.tint(color.opacity(tintOpacity)))` karsiligi.
  final Color? tint;
  final double tintOpacity;

  final double blurSigma;
  final double saturation;

  /// Dolgu override — null ise `RifloColors.glassFill`.
  final Color? fill;

  /// Opak gradyan dolgu — brand gradyanli secim durumlari (secili filtre
  /// kapsulu, oynat butonu). Verilirse [fill] ve [tint] yoksayilir; cam
  /// kenarlik highlight'i gradyanin ustunde korunur.
  final Gradient? gradient;

  final EdgeInsetsGeometry padding;
  final List<BoxShadow> shadows;
  final double borderWidth;

  /// Kenarlik alpha carpani — hover'da aydinlatma icin (1 = canonical cam
  /// kenarligi, >1 daha parlak). Hover animasyonu lerp ile surdurulebilir.
  final double borderEmphasis;

  ShapeBorder get _shape =>
      shape ?? RifloRadius.shape(radius ?? RifloRadius.card);

  /// saturate(s) renk matrisi — luminance agirlikli (Rec.709).
  static List<double> _saturationMatrix(double s) {
    const rw = 0.2126, gw = 0.7152, bw = 0.0722;
    return <double>[
      rw + (1 - rw) * s,
      gw - gw * s,
      bw - bw * s,
      0,
      0,
      rw - rw * s,
      gw + (1 - gw) * s,
      bw - bw * s,
      0,
      0,
      rw - rw * s,
      gw - gw * s,
      bw + (1 - bw) * s,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final shape = _shape;
    var fillColor = fill ?? RifloColors.glassFill;
    final tintColor = tint;
    if (tintColor != null) {
      fillColor = Color.alphaBlend(
        tintColor.withValues(alpha: tintOpacity),
        fillColor,
      );
    }

    final filter = ui.ImageFilter.compose(
      outer: ui.ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
      inner: ColorFilter.matrix(_saturationMatrix(saturation)),
    );

    return DecoratedBox(
      // Golge clip'in disinda kalmali; squircle path'e gore cizilir.
      decoration: ShapeDecoration(shape: shape, shadows: shadows),
      child: ClipPath.shape(
        shape: shape,
        child: BackdropFilter(
          filter: filter,
          child: CustomPaint(
            foregroundPainter: _GlassBorderPainter(
              shape: shape,
              width: borderWidth,
              emphasis: borderEmphasis,
            ),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: shape,
                color: gradient == null ? fillColor : null,
                gradient: gradient,
              ),
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// Ust-acik/alt-koyu cam kenarligi. Disarisi clip'le kesildigi icin 2x
/// genislikte cizilir — net gorunen ic kenarlik [width] olur.
class _GlassBorderPainter extends CustomPainter {
  _GlassBorderPainter({
    required this.shape,
    required this.width,
    required this.emphasis,
  });

  final ShapeBorder shape;
  final double width;
  final double emphasis;

  static const double _topAlpha = 0.15; // beyaz %15
  static const double _bottomAlpha = 0.05; // beyaz %5

  static Color _scaled(double alpha, double emphasis) {
    return const Color(0xFFFFFFFF).withValues(
      alpha: (alpha * emphasis).clamp(0.0, 1.0),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Canvas strokeWidth=0 hairline olarak cizilir; borderless cam varyantlarinda
    // (filter chipleri) bu istenmeyen ince kenarligi uretir.
    if (width <= 0) return;
    final rect = Offset.zero & size;
    final path = shape.getOuterPath(rect);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width * 2
        ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, [
          _scaled(_topAlpha, emphasis),
          _scaled(_bottomAlpha, emphasis),
        ]),
    );
  }

  @override
  bool shouldRepaint(_GlassBorderPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      oldDelegate.width != width ||
      oldDelegate.emphasis != emphasis;
}

/// Yuvarlak kose cam kart — en sik kullanilan varyant.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.radius = RifloRadius.card,
    this.tint,
    this.tintOpacity = RifloGlass.tintChip,
    this.padding = EdgeInsets.zero,
    this.shadows = const [],
    this.interactive = false,
  });

  final Widget child;
  final double radius;
  final Color? tint;
  final double tintOpacity;
  final EdgeInsetsGeometry padding;
  final List<BoxShadow> shadows;

  /// SwiftUI `.regular.interactive()` — hover'da dolgu guclenir; bu fazda
  /// yalnizca guclu dolgu variantini secer (hover state'i component fazinda).
  final bool interactive;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      radius: radius,
      tint: tint,
      tintOpacity: tintOpacity,
      fill: interactive ? RifloColors.glassFillStrong : null,
      padding: padding,
      shadows: shadows,
      child: child,
    );
  }
}

/// Cam kapsul etiket — Theme.swift `GlassChip` birebir portu:
/// `HStack(spacing: 5)` ikon + `.caption.weight(.semibold)` metin,
/// padding h10/v5, capsule.
class GlassChip extends StatelessWidget {
  const GlassChip({
    super.key,
    required this.text,
    this.icon,
    this.iconSize = 10,
    this.tint,
  });

  final String text;

  /// SwiftUI tarafinda SF Symbol; Flutter tarafinda IconData (component
  /// fazinda icon seti netlesecek).
  final IconData? icon;

  /// SwiftUI `GlassChip`'te `circle.fill` 7pt, diger symboller 10pt —
  /// Flutter'da cagiran secer.
  final double iconSize;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      shape: RifloRadius.capsule,
      tint: tint,
      tintOpacity: RifloGlass.tintChip,
      padding: const EdgeInsets.symmetric(
        horizontal: RifloSpacing.chipPaddingH,
        vertical: RifloSpacing.chipPaddingV,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: iconSize, color: tint ?? RifloColors.textBright),
            const SizedBox(width: RifloSpacing.chipSpacing),
          ],
          Text(text, style: RifloTypography.captionSemibold),
        ],
      ),
    );
  }
}

/// Daire cam ikon yuvasi — `.glassEffect(.regular, in: .circle)` ile cizilen
/// 44/40/32pt ikon cerceveleri (kart oynat butonu, toolbar, kart ikonu).
class GlassCircle extends StatelessWidget {
  const GlassCircle({
    super.key,
    required this.child,
    this.size = RifloSpacing.hitTarget,
    this.tint,
    this.tintOpacity = RifloGlass.tintChip,
    this.gradient,
  });

  final Widget child;
  final double size;
  final Color? tint;
  final double tintOpacity;

  /// Opak gradyan dolgu — brand gradyanli oynat butonu gibi secim/aksiyon
  /// durumlari. Verilirse tint/fill yoksayilir.
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      shape: const CircleBorder(),
      tint: tint,
      tintOpacity: tintOpacity,
      gradient: gradient,
      child: SizedBox(
        width: size,
        height: size,
        child: Center(child: child),
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'riflo_strings.dart';

double rifloHue(String id) {
  var sum = 0;
  for (final scalar in id.runes) {
    sum = (sum * 31 + scalar) & 0xFFFF;
  }
  return 0.50 + (sum % 1000) / 1000.0 * 0.32;
}

Color rifloDeviceAccent(RifloDevice device, {double opacity = 0.85}) {
  return HSVColor.fromAHSV(
    opacity,
    rifloHue(device.id) * 360,
    0.55,
    device.isOnline ? 0.55 : 0.28,
  ).toColor();
}

/// Basin animasyonu — `t` 0 idle, 1 tam hover; snappyFast easing ile
/// surdurulur, boylece renk/kenarlik degisimleri ani degil yumusak olur.
typedef PressableHoverBuilder = Widget Function(
  BuildContext context,
  double hover,
);

class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, required this.onPressed})
    : builder = null;

  /// Hover-aware varyant — [builder] animasyonlu hover degeriyle cagrilir.
  /// Dokunma/hover gerektirmeyen kullanimlar duz constructor'i kullanir.
  const Pressable.builder({
    super.key,
    required this.builder,
    required this.onPressed,
  }) : child = null;

  final Widget? child;
  final PressableHoverBuilder? builder;
  final VoidCallback? onPressed;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable>
    with SingleTickerProviderStateMixin {
  bool _pressed = false;
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: RifloMotion.snappyFast,
    reverseDuration: RifloMotion.snappyFast,
  );

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final builder = widget.builder;
    Widget child = widget.child ?? const SizedBox.shrink();
    return MouseRegion(
      onEnter: (_) => _hover.forward(),
      onExit: (_) => _hover.reverse(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        onTapDown: widget.onPressed == null ? null : (_) => _setPressed(true),
        onTapUp: widget.onPressed == null ? null : (_) => _setPressed(false),
        onTapCancel: widget.onPressed == null
            ? null
            : () => _setPressed(false),
        child: AnimatedScale(
          scale: _pressed ? 0.97 : 1,
          duration: RifloMotion.snappy,
          curve: Curves.easeOutBack,
          child: builder == null
              ? child
              : AnimatedBuilder(
                  animation: _hover,
                  builder: (context, _) => builder(context, _hover.value),
                  child: child,
                ),
        ),
      ),
    );
  }
}

/// Theme.swift BrandMark — macOS tarafi uygulama ikonunu scaleEffect(1.22) ile
/// cizer; burada ikonun 1.22 zoom'lu krop'u `assets/brand/riflo-mark.png`
/// olarak bundle edilir, continuous-corner clip + accent golge birebir.
/// Asset yuklenemezse SwiftUI'daki `letter` fallback'inin esdegeri cizilir.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 36});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        shape: RifloRadius.shape(size * 0.22),
        shadows: RifloGlass.brandMarkShadow(size),
      ),
      child: ClipPath.shape(
        shape: RifloRadius.shape(size * 0.22),
        child: Image.asset(
          'assets/brand/riflo-mark.png',
          width: size,
          height: size,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.high,
          errorBuilder: (context, error, stackTrace) =>
              _BrandMarkLetter(size: size),
        ),
      ),
    );
  }
}

/// Theme.swift `letter` fallback'i — grafit zemin + brand gradyanli R + hairline.
class _BrandMarkLetter extends StatelessWidget {
  const _BrandMarkLetter({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        shape: RifloRadius.shape(size * 0.28),
        color: RifloColors.brandMarkFill,
      ),
      child: CustomPaint(
        foregroundPainter: _ShapeStrokePainter(
          RifloRadius.shape(size * 0.28),
          RifloColors.brandMarkBorder,
        ),
        child: Center(
          // ShaderMask: gradyan harf bounds'ina oturur — SwiftUI foregroundStyle
          // gradyani text frame'ine uygular; onceki sabit-rect shader harfin
          // yalniz gradyanin baslangic dilimini gormesine yol aciyordu.
          child: ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: RifloColors.brandGradientColors,
            ).createShader(rect),
            child: Text(
              'R',
              style: TextStyle(
                fontFamily: RifloTypography.fontFamily,
                fontSize: size * 0.62,
                fontWeight: FontWeight.w800,
                color: RifloColors.textBright,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShapeStrokePainter extends CustomPainter {
  const _ShapeStrokePainter(this.shape, this.color, [this.width = 1]);
  final ShapeBorder shape;
  final Color color;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      shape.getOuterPath(Offset.zero & size),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_ShapeStrokePainter old) =>
      shape != old.shape || color != old.color || width != old.width;
}

/// Cam yuzey + Pressable + hover — SwiftUI `.glassEffect(...).interactive()`
/// uzerine PressableStyle davranisinin tek-bilesen karsiligi. Hover'da dolgu
/// glassFill'den glassFillStrong'a lerp'lenir ve kenarlik hafif aydinlanir
/// (DeviceCard hover referansinin kucuk-kontrol olcegi). Sistematik hover
/// coverage icin nearby pill, remote entry ve benzeri tiklanabilir cam
/// yuzeylerin hepsi buradan gecer.
class GlassPressable extends StatelessWidget {
  const GlassPressable({
    super.key,
    required this.child,
    required this.onPressed,
    this.shape,
    this.radius,
    this.padding = EdgeInsets.zero,
    this.tint,
    this.tintOpacity = RifloGlass.tintChip,
    this.shadows = const [],
    this.borderWidth = 1,
  });

  final Widget child;
  final VoidCallback? onPressed;

  /// Tam shape kontrolu (orn. capsule). Verilirse [radius] yoksayilir.
  final ShapeBorder? shape;
  final double? radius;
  final EdgeInsetsGeometry padding;
  final Color? tint;
  final double tintOpacity;
  final List<BoxShadow> shadows;
  final double borderWidth;

  @override
  Widget build(BuildContext context) {
    return Pressable.builder(
      onPressed: onPressed,
      builder: (context, hover) {
        return GlassSurface(
          shape: shape,
          radius: radius,
          tint: tint,
          tintOpacity: tintOpacity,
          fill: Color.lerp(
            RifloColors.glassFill,
            RifloColors.glassFillStrong,
            hover,
          ),
          borderEmphasis: 1 + 0.6 * hover,
          padding: padding,
          shadows: shadows,
          borderWidth: borderWidth,
          child: child,
        );
      },
    );
  }
}

class RifloButton extends StatelessWidget {
  const RifloButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.prominent = false,
    this.destructive = false,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool prominent;
  final bool destructive;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    // Hover parlaklatmasi DeviceCard referansinin kucuk-kontrol olcegi:
    // prominent'da beyaza dogru hafif lift, duz varyantta dolgu guclenir.
    final base = prominent
        ? (destructive ? RifloColors.danger : RifloColors.accent)
        : RifloColors.inputFill;
    final hovered = prominent
        ? Color.lerp(base, RifloColors.textBright, 0.14)!
        // duz buton zemini inputFill (white 0.08) — cam kartlarin
        // glassFill→strong delta'sinin (+%4) esdegeri white ~0.14.
        : const Color(0x24FFFFFF);
    return Pressable.builder(
      onPressed: enabled ? onPressed : null,
      builder: (context, hover) {
        return Opacity(
          opacity: enabled ? 1 : 0.45,
          child: Container(
            constraints: const BoxConstraints(
              minHeight: RifloSpacingX.buttonMinHeight,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: RifloSpacingX.buttonPaddingH,
              vertical: RifloSpacingX.buttonPaddingV,
            ),
            decoration: ShapeDecoration(
              shape: RifloRadius.shape(RifloRadius.control),
              color: Color.lerp(base, hovered, enabled ? hover : 0),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (busy) ...[
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: RifloColors.textBright,
                    ),
                  ),
                  const SizedBox(width: RifloSpacingX.x8),
                ],
                Text(
                  label,
                  style: RifloTypography.calloutSemibold.copyWith(
                    color: prominent || destructive
                        ? RifloColors.textBright
                        : RifloColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// macOS switch karsiligi — Material Switch'in Transform.scale hack'i yerine
/// dogru olculu custom kapsul toggle. Aktif ray brand accent (blue);
/// yesil macOS system rengi bilincli kullanilmaz (audit karari).
///
/// Olculer SwiftUI `.toggleStyle(.switch)` macOS canonical'ina yaklasik:
/// ray 38x22, thumb 18, ic bosluk 2. Dis padding dokunma hedefini buyutur
/// (gorsel olcuye dokunmaz).
class RifloToggle extends StatelessWidget {
  const RifloToggle({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;

  static const double trackWidth = 38;
  static const double trackHeight = 22;
  static const double thumbSize = 18;
  static const double inset = 2;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Semantics(
      button: true,
      toggled: value,
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => onChanged!(!value) : null,
        child: Padding(
          // Hit-target genisletme — gorsel ray 38x22 kalir.
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
          child: Opacity(
            opacity: enabled ? 1 : 0.45,
            child: AnimatedContainer(
              duration: RifloMotion.snappyFast,
              curve: Curves.easeOut,
              width: trackWidth,
              height: trackHeight,
              padding: const EdgeInsets.all(inset),
              decoration: ShapeDecoration(
                shape: RifloRadius.capsule.copyWith(
                  side: const BorderSide(color: RifloColors.glassBorder),
                ),
                color: value ? RifloColors.accent : RifloColors.inputFill,
              ),
              child: AnimatedAlign(
                duration: RifloMotion.snappyFast,
                curve: Curves.easeOut,
                alignment: value
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Container(
                  width: thumbSize,
                  height: thumbSize,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: RifloColors.textBright,
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x40000000),
                        blurRadius: 3,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class StatusDot extends StatefulWidget {
  const StatusDot({
    super.key,
    required this.color,
    this.size = 7,
    this.pulsing = false,
  });
  final Color color;
  final double size;
  final bool pulsing;

  @override
  State<StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<StatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: RifloMotion.statusPulse,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPulse();
  }

  void _syncPulse() {
    final shouldPulse =
        widget.pulsing && !MediaQuery.disableAnimationsOf(context);
    if (shouldPulse) {
      if (!_controller.isAnimating) _controller.repeat(reverse: true);
    } else if (_controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dot = Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color),
    );
    if (!widget.pulsing) return dot;
    return FadeTransition(
      opacity: Tween(begin: 0.55, end: 1.0).animate(_controller),
      child: dot,
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title, this.detail});
  final String title;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(title, style: RifloTypography.sectionHeader),
        if (detail != null) ...[
          const SizedBox(width: RifloSpacingX.x8),
          Flexible(
            child: Text(
              detail!,
              style: RifloTypography.subheadline,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );
  }
}

class DevicePreview extends StatelessWidget {
  const DevicePreview({super.key, required this.device});
  final RifloDevice device;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: RifloSpacingX.previewAspect,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final side = constraints.biggest.shortestSide;
          final glow = rifloDeviceAccent(device);
          return Opacity(
            opacity: device.isOnline ? 1 : 0.72,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [RifloColorsX.previewTop, RifloColorsX.previewBottom],
                ),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(0, -0.16),
                        radius: 0.78,
                        colors: [glow, Colors.transparent],
                      ),
                    ),
                  ),
                  Positioned(
                    left: side * 0.19,
                    right: side * 0.19,
                    top: side * 0.735,
                    height: side * 0.07,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(99),
                        color: RifloColorsX.previewShadow,
                        boxShadow: [
                          BoxShadow(
                            color: RifloColorsX.previewShadow,
                            blurRadius: side * 0.03,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Center(
                    child: Transform.translate(
                      offset: Offset(0, -side * 0.02),
                      child: ShaderMask(
                        blendMode: BlendMode.srcIn,
                        shaderCallback: (rect) => const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            RifloColors.textBright,
                            RifloColorsX.previewIconBottom,
                          ],
                        ).createShader(rect),
                        child: Icon(
                          device.icon,
                          size: side * 0.50,
                          weight: 100,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class DeviceCard extends StatefulWidget {
  const DeviceCard({
    super.key,
    required this.device,
    required this.onPressed,
    this.onForget,
    this.onWake,
    this.compact = false,
    this.inSession = false,
  });
  final RifloDevice device;
  final VoidCallback onPressed;
  final VoidCallback? onForget;
  final VoidCallback? onWake;
  final bool compact;
  final bool inSession;

  @override
  State<DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<DeviceCard> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: AnimatedScale(
        scale: _hovering ? 1.02 : 1,
        duration: RifloMotion.snappy,
        child: AnimatedContainer(
          duration: RifloMotion.snappy,
          decoration: ShapeDecoration(
            shape: RifloRadius.shape(RifloRadius.card),
            shadows: _hovering
                ? RifloGlass.cardShadowHover
                : RifloGlass.cardShadow,
          ),
          child: Pressable(
            onPressed: widget.onPressed,
            child: ClipPath.shape(
              shape: RifloRadius.shape(RifloRadius.card),
              child: CustomPaint(
                foregroundPainter: _ShapeStrokePainter(
                  RifloRadius.shape(RifloRadius.card),
                  _hovering ? RifloColors.accent : RifloColors.glassBorder,
                  _hovering ? 1.5 : 1,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DevicePreview(device: device),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.center,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            RifloColors.cardShadeMid,
                            RifloColors.cardShadeBottom,
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(
                        RifloSpacing.deviceCardPadding,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              GlassCircle(
                                size: RifloSpacingX.deviceIconCircle,
                                child: Icon(
                                  device.icon,
                                  size: 15,
                                  color: RifloColors.textBright,
                                ),
                              ),
                              const Spacer(),
                              if (widget.inSession)
                                GlassChip(
                                  text: S.active,
                                  icon: Icons.circle,
                                  iconSize: 7,
                                  tint: RifloColors.accent,
                                )
                              else if (device.isOnline)
                                GlassChip(
                                  text: S.online,
                                  icon: Icons.circle,
                                  iconSize: 7,
                                  tint: RifloColors.online,
                                ),
                            ],
                          ),
                          const Spacer(),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      device.displayName,
                                      style: widget.compact
                                          ? RifloTypography.sectionHeader
                                          : RifloTypography.cardTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(
                                      height: RifloSpacingX.deviceTitleSpacing,
                                    ),
                                    Text(
                                      device.statusText,
                                      style: RifloTypography.caption.copyWith(
                                        color: RifloColors.cardSubtitle,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: RifloSpacingX.x12),
                              if (widget.onWake != null)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Pressable(
                                    onPressed: widget.onWake,
                                    child: const GlassCircle(
                                      size: 38,
                                      tint: RifloColors.warning,
                                      child: Icon(
                                        Icons.bolt,
                                        size: 17,
                                        color: RifloColors.textBright,
                                      ),
                                    ),
                                  ),
                                ),
                              AnimatedOpacity(
                                opacity: _hovering || widget.compact ? 1 : 0,
                                duration: RifloMotion.snappyFast,
                                child: AnimatedScale(
                                  scale: _hovering || widget.compact ? 1 : 0.7,
                                  duration: RifloMotion.snappyFast,
                                  child: const GlassCircle(
                                    // Brand gradyan — quality segment ve chat
                                    // balonuyla ayni secim/aksiyon dili
                                    // (flat accent tint yerine).
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: RifloColors.brandGradientColors,
                                    ),
                                    child: Icon(
                                      Icons.play_arrow_rounded,
                                      size: 18,
                                      color: RifloColors.textBright,
                                    ),
                                  ),
                                ),
                              ),
                              if (widget.onForget != null)
                                Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  child: PopupMenuButton<String>(
                                    tooltip: S.deviceActions,
                                    color: RifloColorsX.menuSurface,
                                    shape: RifloRadius.shape(
                                      RifloRadius.control,
                                    ),
                                    itemBuilder: (context) => [
                                      PopupMenuItem(
                                        value: 'connect',
                                        child: Text(S.connect),
                                      ),
                                      PopupMenuItem(
                                        value: 'forget',
                                        child: Text(
                                          S.forgetDevice,
                                          style: TextStyle(
                                            color: RifloColors.danger,
                                          ),
                                        ),
                                      ),
                                    ],
                                    onSelected: (value) {
                                      if (value == 'connect') {
                                        widget.onPressed();
                                      }
                                      if (value == 'forget') {
                                        widget.onForget?.call();
                                      }
                                    },
                                    child: const GlassCircle(
                                      size: 44,
                                      child: Icon(
                                        Icons.more_horiz,
                                        color: RifloColors.textBright,
                                        size: 18,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class NearbyPill extends StatelessWidget {
  const NearbyPill({super.key, required this.device, required this.onPressed});
  final RifloDevice device;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GlassPressable(
      onPressed: onPressed,
      shape: RifloRadius.capsule,
      padding: const EdgeInsets.only(
        left: RifloSpacingX.nearbyPaddingLeading,
        right: RifloSpacingX.nearbyPaddingTrailing,
        top: RifloSpacingX.nearbyPaddingV,
        bottom: RifloSpacingX.nearbyPaddingV,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: RifloSpacingX.nearbyIconCircle,
            height: RifloSpacingX.nearbyIconCircle,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              // macOS NearbyPill parity: brand gradyan %25 — soluk tint,
              // dolu gradyan degil.
              gradient: LinearGradient(
                colors: [
                  for (final color in RifloColors.brandGradientColors)
                    color.withValues(alpha: 0.25),
                ],
              ),
            ),
            child: Icon(
              device.icon,
              size: 19,
              color: RifloColors.textBright.withValues(alpha: 0.92),
            ),
          ),
          const SizedBox(width: RifloSpacingX.x12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                device.displayName,
                style: RifloTypography.headline,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                '${device.platform.label} · ${S.localNetwork}',
                style: RifloTypography.caption.copyWith(
                  color: RifloColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(width: RifloSpacingX.x12),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: RifloSpacingX.nearbyPairPaddingH,
              vertical: RifloSpacingX.nearbyPairPaddingV,
            ),
            decoration: const ShapeDecoration(
              shape: RifloRadius.capsule,
              gradient: LinearGradient(
                colors: RifloColors.brandGradientColors,
              ),
            ),
            child: Text(S.pair, style: RifloTypography.calloutSemibold),
          ),
        ],
      ),
    );
  }
}

class RadarIcon extends StatefulWidget {
  const RadarIcon({super.key, required this.icon});
  final IconData icon;

  @override
  State<RadarIcon> createState() => _RadarIconState();
}

class _RadarIconState extends State<RadarIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MediaQuery.disableAnimationsOf(context) && !_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: RifloSpacingX.emptyRadarDiameter,
      height: RifloSpacingX.emptyRadarHeight,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return Stack(
            alignment: Alignment.topCenter,
            clipBehavior: Clip.none,
            children: [
              for (var index = 0; index < 2; index++)
                Positioned(
                  top: 76,
                  child: Transform.scale(
                    scale:
                        0.35 + ((_controller.value + index * 0.5) % 1) * 0.72,
                    child: Opacity(
                      opacity: 1 - ((_controller.value + index * 0.5) % 1),
                      child: Container(
                        width: RifloSpacingX.emptyRadarDiameter,
                        height: RifloSpacingX.emptyRadarDiameter,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: RifloColors.cyan.withValues(alpha: 0.35),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              child!,
            ],
          );
        },
        child: Container(
          width: RifloSpacingX.emptyIconCircle,
          height: RifloSpacingX.emptyIconCircle,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: RifloColors.cyan.withValues(alpha: 0.14),
            border: Border.all(color: RifloColors.cyan.withValues(alpha: 0.24)),
          ),
          child: Icon(widget.icon, size: 32, color: RifloColors.cyan),
        ),
      ),
    );
  }
}

/// Bos-durum kapsiyi — emptyChild'i minimum gorunum suresince tutar.
///
/// mDNS LAN'da ilk cihazi 100-300ms icinde dusurdugu icin bos-kutuphane
/// radari kapi olmadan flash'lanir; kullanici taramanin gercekten calisip
/// calismadigini algilayamaz. Kapi sozlesmesi:
///   - Bos durum gorunurde en az [minVisible] kalir; icerik bu sure icinde
///     gelirse gecis, sure dolunca crossfade ile yapilir.
///   - Bos durum [minVisible]'i zaten astiysa icerik gelir gelmez crossfade.
///   - Sayfa hic bos acilmadiysa (paired cihazlarla baslangic) kapi hic
///     devreye girmez — icerik beklemeden dogrudan gosterilir.
///   - Her bos-episode kendi sayacini baslatir (cihaz kaybolup geri gelme
///     flash'i da ayni sekilde yumusatilir).
class EmptyStateGate extends StatefulWidget {
  const EmptyStateGate({
    super.key,
    required this.empty,
    required this.emptyChild,
    required this.child,
    this.minVisible = RifloMotion.emptyStateMinVisible,
    this.fadeDuration = RifloMotion.snappy,
  });

  final bool empty;
  final Widget emptyChild;
  final Widget child;
  final Duration minVisible;
  final Duration fadeDuration;

  @override
  State<EmptyStateGate> createState() => _EmptyStateGateState();
}

class _EmptyStateGateState extends State<EmptyStateGate> {
  late bool _showingEmpty = widget.empty;
  bool _minElapsed = false;
  bool _exitPending = false;
  Timer? _minTimer;

  @override
  void initState() {
    super.initState();
    if (_showingEmpty) _startEpisode();
  }

  void _startEpisode() {
    _minTimer?.cancel();
    _minElapsed = false;
    _minTimer = Timer(widget.minVisible, () {
      if (!mounted) return;
      setState(() {
        _minElapsed = true;
        if (_exitPending) {
          _showingEmpty = false;
          _exitPending = false;
        }
      });
    });
  }

  @override
  void didUpdateWidget(EmptyStateGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.empty == _showingEmpty) return;
    if (widget.empty) {
      // Icerik -> bos: gecikme yok, crossfade ile bos duruma don.
      setState(() => _showingEmpty = true);
      _startEpisode();
    } else if (_minElapsed) {
      setState(() => _showingEmpty = false);
    } else {
      // Minimum sure dolmadi — radar gorunurde kalir, sayac ciktiyi tetikler.
      setState(() => _exitPending = true);
    }
  }

  @override
  void dispose() {
    _minTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: widget.fadeDuration,
      child: KeyedSubtree(
        key: ValueKey(_showingEmpty ? 'empty' : 'content'),
        child: _showingEmpty ? widget.emptyChild : widget.child,
      ),
    );
  }
}

/// Kutuphane header'i tarama mikro-gostergesi — kucuk radar nabzi.
/// Gorunurluk penceresi library_page'de zaman-kutulu kurulur (discovery
/// hic durmadigi icin kalici sinyal yok); bu widget yalniz cizim+animasyon.
class ScanningPulse extends StatefulWidget {
  const ScanningPulse({super.key, this.size = 14});

  final double size;

  @override
  State<ScanningPulse> createState() => _ScanningPulseState();
}

class _ScanningPulseState extends State<ScanningPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: RifloMotion.statusPulse,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MediaQuery.disableAnimationsOf(context) && !_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ring = widget.size;
    return SizedBox(
      width: ring,
      height: ring,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              Transform.scale(
                scale: 0.45 + _controller.value * 0.75,
                child: Opacity(
                  opacity: 1 - _controller.value,
                  child: Container(
                    width: ring,
                    height: ring,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: RifloColors.cyan.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                ),
              ),
              child!,
            ],
          );
        },
        child: Container(
          width: ring * 0.34,
          height: ring * 0.34,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: RifloColors.cyan,
          ),
        ),
      ),
    );
  }
}

class EmptyLibraryState extends StatelessWidget {
  const EmptyLibraryState({super.key});

  @override
  Widget build(BuildContext context) {
    final steps = [
      (Icons.desktop_mac_outlined, S.emptyStep1),
      (Icons.pin_outlined, S.emptyStep2),
      (Icons.touch_app_outlined, S.emptyStep3),
    ];
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const RadarIcon(icon: Icons.desktop_windows_outlined),
          const SizedBox(height: 8),
          Text(S.searchingForDevices, style: RifloTypographyX.title2Semibold),
          const SizedBox(height: RifloSpacingX.x8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 470),
            child: Text(
              S.emptyLibraryHint,
              textAlign: TextAlign.center,
              style: RifloTypography.body.copyWith(
                color: RifloColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: RifloSpacingX.x20),
          Wrap(
            spacing: RifloSpacingX.x10,
            runSpacing: RifloSpacingX.x10,
            alignment: WrapAlignment.center,
            children: [
              for (final (index, step) in steps.indexed)
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: RifloSpacingX.emptyStepMinWidth,
                    minHeight: RifloSpacingX.emptyStepMinHeight,
                  ),
                  child: GlassCard(
                    radius: RifloRadius.stepCard,
                    padding: const EdgeInsets.all(13),
                    child: SizedBox(
                      width: 150,
                      child: Stack(
                        children: [
                          Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  step.$1,
                                  color: RifloColors.accent,
                                  size: 18,
                                ),
                                const SizedBox(height: RifloSpacingX.x8),
                                Text(
                                  step.$2,
                                  textAlign: TextAlign.center,
                                  style: RifloTypography.caption.copyWith(
                                    color: RifloColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Positioned(
                            top: 0,
                            right: 0,
                            child: Text(
                              '${index + 1}',
                              style: RifloTypography.captionSemibold.copyWith(
                                color: RifloColors.textTertiary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class FilterBar extends StatelessWidget {
  const FilterBar({super.key, required this.selected, required this.onChanged});
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    // Filtre id'leri stabil; etiketler build sirasinda aktif dilde cozulur.
    // mac/windows platform adlari iki dilde de ayni oldugundan tabloya girmedi.
    final labels = {
      'all': S.filterAll,
      'online': S.filterOnline,
      'mac': 'Mac',
      'windows': 'Windows',
    };
    return Wrap(
      spacing: RifloSpacing.filterBarSpacing,
      runSpacing: RifloSpacing.filterBarSpacing,
      children: [
        for (final filter in labels.keys)
          _FilterChip(
            label: labels[filter]!,
            selected: selected == filter,
            onPressed: () => onChanged(filter),
          ),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Pressable.builder(
      onPressed: onPressed,
      builder: (context, hover) {
        return GlassSurface(
          shape: RifloRadius.capsule,
          // Secili kapsul brand gradyan — quality segment + chat balonu +
          // oynat butonuyla ayni secim dili (flat accent tint yerine).
          gradient: selected
              ? const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: RifloColors.brandGradientColors,
                )
              : null,
          fill: selected
              ? null
              : Color.lerp(
                  const Color(0x00000000),
                  RifloColors.glassFillStrong,
                  hover,
                ),
          // Secimsiz chip'ler artik ciplak metin degil — cam kenarligin
          // ince kapsul siniry cizgisi her durumda gorunur.
          borderWidth: 1,
          borderEmphasis: 1 + 0.6 * hover,
          padding: const EdgeInsets.symmetric(
            horizontal: RifloSpacing.filterChipPaddingH,
            vertical: RifloSpacing.filterChipPaddingV,
          ),
          child: AnimatedDefaultTextStyle(
            duration: RifloMotion.snappyFast,
            style: RifloTypography.captionSemibold.copyWith(
              color: selected || hover > 0.5
                  ? RifloColors.textBright
                  : RifloColors.textPrimary,
            ),
            child: Text(label),
          ),
        );
      },
    );
  }
}

/// Cam onay dialogu — pairing sheet estetigiyle tutarli yikici-aksiyon
/// onaylama yuzeyi. Material AlertDialog kalintisinin glass karsiligi;
/// library ve settings'teki cihaz-unutma onaylari tek yuzeyden gecer.
///
/// true: kullanici onayladi; false/null: vazgecti ya da disari tikladi.
Future<bool?> showRifloConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
}) {
  return showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (_) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: RifloSpacingX.dialogMaxWidth,
        ),
        child: GlassCard(
          radius: RifloRadius.hero,
          padding: const EdgeInsets.all(RifloSpacing.sheetPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: RifloTypography.sheetTitle),
              const SizedBox(height: RifloSpacingX.x10),
              Text(
                message,
                style: RifloTypography.body.copyWith(
                  color: RifloColors.textSecondary,
                ),
              ),
              const SizedBox(height: RifloSpacingX.x20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  RifloButton(
                    label: S.cancel,
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                  const SizedBox(width: RifloSpacingX.x10),
                  RifloButton(
                    label: confirmLabel,
                    prominent: true,
                    destructive: true,
                    onPressed: () => Navigator.of(context).pop(true),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

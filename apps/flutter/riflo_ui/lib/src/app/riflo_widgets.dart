import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'riflo_strings.dart';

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
  bool _showFocus = false;
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: RifloMotion.snappyFast,
    reverseDuration: RifloMotion.snappyFast,
  );

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  void _setHovered(bool value, bool reduceMotion) {
    if (widget.builder == null) return;
    if (reduceMotion) {
      _hover.value = value ? 1 : 0;
    } else if (value) {
      _hover.forward();
    } else {
      _hover.reverse();
    }
  }

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final builder = widget.builder;
    final enabled = widget.onPressed != null;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final child = widget.child ?? const SizedBox.shrink();
    return Semantics(
      button: true,
      enabled: enabled,
      child: MouseRegion(
        onEnter: enabled ? (_) => _setHovered(true, reduceMotion) : null,
        onExit: (_) => _setHovered(false, reduceMotion),
        child: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
                ActivateIntent(),
            SingleActivator(
              LogicalKeyboardKey.numpadEnter,
              includeRepeats: false,
            ): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
                ActivateIntent(),
          },
          child: FocusableActionDetector(
            enabled: enabled,
            mouseCursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
            onShowFocusHighlight: (value) {
              if (_showFocus != value) setState(() => _showFocus = value);
            },
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) => widget.onPressed?.call(),
              ),
            },
            child: CustomPaint(
              foregroundPainter: _showFocus && enabled
                  ? _ShapeStrokePainter(
                      RifloRadius.shape(RifloRadius.control),
                      RifloColors.cyan,
                      2,
                    )
                  : null,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onPressed,
                onTapDown: enabled ? (_) => _setPressed(true) : null,
                onTapUp: enabled ? (_) => _setPressed(false) : null,
                onTapCancel: enabled ? () => _setPressed(false) : null,
                child: AnimatedScale(
                  scale: _pressed && enabled && !reduceMotion ? 0.97 : 1,
                  duration: reduceMotion
                      ? Duration.zero
                      : RifloMotion.snappyFast,
                  curve: Curves.easeOutCubic,
                  child: builder == null
                      ? child
                      : AnimatedBuilder(
                          animation: _hover,
                          builder: (context, _) =>
                              builder(context, _hover.value),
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
                alignment: value ? Alignment.centerRight : Alignment.centerLeft,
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

class DeviceCard extends StatelessWidget {
  const DeviceCard({
    super.key,
    required this.device,
    required this.onPressed,
    this.onForget,
    this.onWake,
    this.inSession = false,
  });
  final RifloDevice device;
  final VoidCallback onPressed;
  final VoidCallback? onForget;
  final VoidCallback? onWake;
  final bool inSession;

  @override
  Widget build(BuildContext context) {
    final status = inSession
        ? S.active
        : device.isOnline
        ? S.online
        : S.offline;
    final statusColor = inSession
        ? RifloColors.accent
        : device.isOnline
        ? RifloColors.online
        : RifloColors.textSecondary;
    final detail = device.statusText == status ? null : device.statusText;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
    );
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape.copyWith(
          side: const BorderSide(color: RifloColors.workspaceBorder),
        ),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            RifloColors.workspacePanelTop,
            RifloColors.workspacePanelBottom,
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: RifloColors.workspaceRaised,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        device.icon,
                        size: 21,
                        color: RifloColors.cyan,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        status,
                        textAlign: TextAlign.end,
                        style: RifloTypography.callout.copyWith(
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  device.displayName,
                  style: RifloTypography.sectionHeader,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (detail != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      detail,
                      style: RifloTypography.callout.copyWith(
                        color: RifloColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 1, color: RifloColors.workspaceBorder),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    hint: device.displayName,
                    child: TextButton.icon(
                      onPressed: onPressed,
                      icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                      label: Text(S.connect),
                      style: TextButton.styleFrom(
                        alignment: AlignmentDirectional.centerStart,
                        minimumSize: const Size(0, 44),
                        foregroundColor: RifloColors.cyan,
                      ),
                    ),
                  ),
                ),
                if (onWake != null || onForget != null)
                  PopupMenuButton<String>(
                    tooltip: S.deviceActions,
                    icon: const Icon(Icons.more_horiz),
                    color: RifloColorsX.menuSurface,
                    onSelected: (value) {
                      if (value == 'wake') onWake?.call();
                      if (value == 'forget') onForget?.call();
                    },
                    itemBuilder: (context) => [
                      if (onWake != null)
                        PopupMenuItem(value: 'wake', child: Text(S.wake)),
                      if (onForget != null)
                        PopupMenuItem(
                          value: 'forget',
                          child: Text(
                            S.forgetDevice,
                            style: const TextStyle(color: RifloColors.danger),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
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
      radius: 12,
      padding: const EdgeInsets.all(10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(
              borderRadius: BorderRadius.all(Radius.circular(10)),
              color: RifloColors.workspaceRaised,
            ),
            child: Icon(device.icon, size: 19, color: RifloColors.cyan),
          ),
          const SizedBox(width: RifloSpacingX.x12),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  device.displayName,
                  style: RifloTypography.headline,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${device.platform.label} · ${S.localNetwork}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: RifloTypography.caption.copyWith(
                    color: RifloColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: RifloSpacingX.x12),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: RifloSpacingX.nearbyPairPaddingH,
              vertical: RifloSpacingX.nearbyPairPaddingV,
            ),
            decoration: const ShapeDecoration(
              shape: RifloRadius.capsule,
              color: RifloColors.cyan,
            ),
            child: Text(
              S.pair,
              style: RifloTypography.calloutSemibold.copyWith(
                color: RifloColors.workspaceRail,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Decorative pulse; the discovery section owns the status and its label.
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
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.reset();
    } else if (!_controller.isAnimating) {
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

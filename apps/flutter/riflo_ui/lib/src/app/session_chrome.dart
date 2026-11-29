import 'package:material_ui/material_ui.dart';

import '../theme/riflo_theme.dart';
import 'audio/audio_playback_controller.dart';
import 'chat_panel.dart';
import 'monitor_picker.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';
import 'session_controller.dart';

/// Bitrate insan-okunur — apple stats parity'si (kbps altinda bps yuvarlanir).
String formatBitrate(int bps) {
  if (bps >= 1000000) return '${(bps / 1000000).toStringAsFixed(1)} Mbps';
  if (bps >= 1000) return '${(bps / 1000).round()} kbps';
  return '$bps bps';
}

/// Oturum fazı → chrome durum noktası. Yeşil yalnızca gerçek bağlı fazıdır;
/// bağlanıyor/yeniden bağlanıyor amber, failed error rengi.
Color sessionPhaseDotColor(SessionPhase phase) => switch (phase) {
  SessionPhase.connecting => RifloColors.warning,
  SessionPhase.connected => RifloColors.online,
  SessionPhase.reconnecting => RifloColors.warning,
  SessionPhase.failed => RifloColors.danger,
};

/// Ust cam kontrol cubugu — macOS SessionChrome parity'si:
/// merkezde floating capsule; cihaz adi, canli istatistik, kalite, monitor,
/// mic/ses, dosya aksiyonlari, sohbet ve baglantiyi kes kontrolleri.
class SessionChrome extends StatelessWidget {
  const SessionChrome({
    super.key,
    required this.controller,
    required this.audio,
    required this.deviceName,
    required this.onDisconnect,
    required this.onSendFiles,
    required this.onBrowseFiles,
  });

  final SessionController controller;
  final AudioPlaybackController audio;
  final String deviceName;
  final VoidCallback onDisconnect;
  final VoidCallback onSendFiles;
  final VoidCallback onBrowseFiles;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        controller,
        controller.chat,
        controller.microphone,
        audio.mutedListenable,
      ]),
      builder: (context, _) {
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width - 32,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: GlassSurface(
                shape: RifloRadius.capsule,
                shadows: RifloGlass.cardShadow,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StatusDot(
                      color: sessionPhaseDotColor(controller.phase),
                      pulsing: controller.phase == SessionPhase.connecting,
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 170),
                      child: Text(
                        deviceName,
                        style: RifloTypography.calloutSemibold.copyWith(
                          color: RifloColors.textBright,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    StatsLabel(controller: controller),
                    const SizedBox(width: 10),
                    QualitySelector(controller: controller),
                    if (controller.monitors.hasMultiple) ...[
                      const SizedBox(width: 10),
                      MonitorPicker(selection: controller.monitors),
                      const SizedBox(width: 8),
                    ],
                    _MicButton(controller: controller.microphone),
                    const SizedBox(width: 8),
                    _AudioMuteButton(audio: audio),
                    const SizedBox(width: 8),
                    _ChromeIconButton(
                      tooltip: S.sendFiles,
                      icon: Icons.upload_file,
                      onPressed: onSendFiles,
                    ),
                    const SizedBox(width: 8),
                    _ChromeIconButton(
                      tooltip: S.browseRemoteFiles,
                      icon: Icons.folder_open,
                      onPressed: onBrowseFiles,
                    ),
                    const SizedBox(width: 8),
                    ChatButton(controller: controller),
                    const SizedBox(width: 8),
                    Pressable(
                      onPressed: onDisconnect,
                      child: const GlassCircle(
                        size: 32,
                        tint: RifloColors.danger,
                        tintOpacity: 0.3,
                        child: Icon(
                          Icons.power_settings_new_rounded,
                          size: 15,
                          color: RifloColors.textBright,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ChromeIconButton extends StatelessWidget {
  const _ChromeIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Pressable(
        onPressed: onPressed,
        child: GlassCircle(
          size: 32,
          child: Icon(icon, size: 15, color: RifloColors.textBright),
        ),
      ),
    );
  }
}

class _MicButton extends StatelessWidget {
  const _MicButton({required this.controller});

  final SessionMicController controller;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: S.microphone,
      child: Opacity(
        opacity: controller.available ? 1 : 0.35,
        child: Pressable(
          onPressed: controller.available ? controller.toggle : null,
          child: GlassCircle(
            size: 32,
            tint: controller.enabled ? RifloColors.accent : null,
            tintOpacity: controller.enabled ? 0.45 : RifloGlass.tintChip,
            child: Icon(
              controller.enabled ? Icons.mic : Icons.mic_none_outlined,
              size: 15,
              color: RifloColors.textBright,
            ),
          ),
        ),
      ),
    );
  }
}

class _AudioMuteButton extends StatelessWidget {
  const _AudioMuteButton({required this.audio});

  final AudioPlaybackController audio;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: audio.muted ? S.unmuteAudio : S.muteAudio,
      child: Pressable(
        onPressed: audio.toggleMuted,
        child: GlassCircle(
          size: 32,
          tint: audio.muted ? RifloColors.warning : null,
          tintOpacity: audio.muted ? 0.35 : RifloGlass.tintChip,
          child: Icon(
            audio.muted ? Icons.volume_off_outlined : Icons.volume_up_outlined,
            size: 15,
            color: RifloColors.textBright,
          ),
        ),
      ),
    );
  }
}

/// Canli istatistik — "60 fps · 12 ms" kucuk mono; tiklayinca detay popover.
class StatsLabel extends StatelessWidget {
  const StatsLabel({super.key, required this.controller});

  final SessionController controller;

  @override
  Widget build(BuildContext context) {
    final rttText = controller.rttMs >= 0
        ? ' · ${controller.rttMs.toStringAsFixed(0)} ms'
        : '';
    return Pressable(
      onPressed: () => showGlassPopover(
        context,
        width: 230,
        child: _StatsDetail(controller: controller),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Text(
          '${controller.fps} fps$rttText',
          style: RifloTypography.statsMono.copyWith(
            color: RifloColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _StatsDetail extends StatelessWidget {
  const _StatsDetail({required this.controller});

  final SessionController controller;

  @override
  Widget build(BuildContext context) {
    String rtt() => controller.rttMs >= 0
        ? '${controller.rttMs.toStringAsFixed(1)} ms'
        : '—';
    final rows = <(String, String)>[
      (S.frameRate, '${controller.fps} fps'),
      (S.networkLatency, rtt()),
      (S.bitrate, formatBitrate(controller.bitrateBps)),
      (
        S.pathLabel,
        controller.isOnlinePath ? S.internetPath : S.localNetworkPath,
      ),
    ];
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(S.connectionDetails, style: RifloTypography.headline),
          const SizedBox(height: 10),
          for (final (label, value) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: RifloTypography.callout.copyWith(
                        color: RifloColors.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    value,
                    style: RifloTypography.statsMono.copyWith(
                      color: RifloColors.textBright,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Kalite secici — uc kapsul segment (Akici/Dengeli/Keskin), apple parity.
class QualitySelector extends StatelessWidget {
  const QualitySelector({super.key, required this.controller});

  final SessionController controller;

  static List<String> get _labels => [
    S.qualitySmooth,
    S.qualityBalanced,
    S.qualitySharp,
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: ShapeDecoration(
        shape: RifloRadius.capsule,
        color: RifloColors.inputFill,
      ),
      padding: const EdgeInsets.all(2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Pressable(
              onPressed: () => controller.setQuality(i),
              child: AnimatedContainer(
                duration: RifloMotion.snappyFast,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: ShapeDecoration(
                  shape: RifloRadius.capsule,
                  color: controller.quality == i
                      ? RifloColors.accent.withValues(alpha: 0.55)
                      : const Color(0x00000000),
                ),
                child: Text(
                  _labels[i],
                  style: RifloTypography.captionSemibold.copyWith(
                    color: controller.quality == i
                        ? RifloColors.textBright
                        : RifloColors.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Sohbet butonu — okunmamis rozetiyle; tiklayinca panel popover'i.
class ChatButton extends StatelessWidget {
  const ChatButton({super.key, required this.controller});

  final SessionController controller;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onPressed: () => showGlassPopover(
        context,
        width: 340,
        child: ChatPanel(controller: controller.chat),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          const GlassCircle(
            size: 32,
            child: Icon(
              Icons.chat_bubble_outline_rounded,
              size: 15,
              color: RifloColors.textBright,
            ),
          ),
          Positioned(
            right: -2,
            top: -2,
            child: ChatBadge(count: controller.chat.unread),
          ),
        ],
      ),
    );
  }
}

/// Acik glass popover sayisi — session chrome auto-hide zamanlayicisi
/// popover acikken cubugu gizlemez.
final ValueNotifier<int> glassPopoverDepth = ValueNotifier<int>(0);

/// Hafif cam popover — tik-disari kapatilir. Monitor picker kendi ozel
/// overlay'ini kullanir (anchor'a hizali); bu genel amacli merkez paneldir.
Future<void> showGlassPopover(
  BuildContext context, {
  required Widget child,
  double width = 320,
}) {
  glassPopoverDepth.value++;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'dismiss',
    barrierColor: const Color(0x00000000),
    transitionDuration: RifloMotion.snappyFast,
    pageBuilder: (context, _, _) => Center(
      child: Material(
        type: MaterialType.transparency,
        child: GlassSurface(
          radius: RifloRadius.control,
          shadows: RifloGlass.cardShadow,
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
    transitionBuilder: (context, animation, _, child) => FadeTransition(
      opacity: animation,
      child: ScaleTransition(
        scale: Tween<double>(
          begin: 0.96,
          end: 1,
        ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOut)),
        child: child,
      ),
    ),
  ).whenComplete(() => glassPopoverDepth.value--);
}

/// Baglanti fazi overlay'i — connecting spinner / reconnecting karti /
/// failed karti. Video katmanina DOKUNMAZ; ustune yerlesir.
class SessionStatusOverlay extends StatelessWidget {
  const SessionStatusOverlay({
    super.key,
    required this.controller,
    required this.deviceName,
    required this.onDisconnect,
  });

  final SessionController controller;
  final String deviceName;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        switch (controller.phase) {
          case SessionPhase.connected:
            return const SizedBox.shrink();
          case SessionPhase.connecting:
            return _Scrim(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: RifloColors.textBright,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    S.connectingTo(deviceName),
                    style: RifloTypography.callout.copyWith(
                      color: RifloColors.textSecondary,
                    ),
                  ),
                ],
              ),
            );
          case SessionPhase.reconnecting:
            return Positioned(
              left: 0,
              right: 0,
              bottom: 20,
              child: Center(
                child: GlassSurface(
                  radius: RifloRadius.control,
                  shadows: RifloGlass.cardShadow,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: RifloColors.textBright,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            S.reconnecting,
                            style: RifloTypography.calloutSemibold.copyWith(
                              color: RifloColors.textBright,
                            ),
                          ),
                          Text(
                            S.reconnectAttempt(controller.reconnectAttempt),
                            style: RifloTypography.caption2,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          case SessionPhase.failed:
            return _Scrim(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.cloud_off_rounded,
                    size: 30,
                    color: RifloColors.textTertiary,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    S.connectionLost,
                    style: RifloTypography.callout.copyWith(
                      color: RifloColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 14),
                  RifloButton(label: S.disconnect, onPressed: onDisconnect),
                ],
              ),
            );
        }
      },
    );
  }
}

class _Scrim extends StatelessWidget {
  const _Scrim({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Container(
        color: RifloColors.sessionBlack.withValues(alpha: 0.45),
        child: Center(child: child),
      ),
    );
  }
}

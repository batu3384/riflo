import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/device_directory.dart';
import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'chat_panel.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';
import 'session_chrome.dart';

class ThisDevicePage extends StatefulWidget {
  const ThisDevicePage({super.key, required this.directory});
  final RifloDirectory directory;

  @override
  State<ThisDevicePage> createState() => _ThisDevicePageState();
}

class _ThisDevicePageState extends State<ThisDevicePage> {
  Timer? _timer;
  bool _pairingVisible = false;
  String _qrPayload = '';

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshPairing(),
    );
  }

  Future<void> _refreshPairing() async {
    if (!_pairingVisible || !widget.directory.localInfo.sharingEnabled) return;
    final status = await widget.directory.pairingStatus();
    if (status != 'valid') {
      try {
        await widget.directory.beginPairing();
        await _loadQr();
      } catch (_) {}
    }
  }

  Future<void> _loadQr() async {
    try {
      final payload = await widget.directory.pairingQrPayload();
      if (mounted) setState(() => _qrPayload = payload);
    } catch (_) {}
  }

  Future<void> _sharingChanged(bool enabled) async {
    try {
      await widget.directory.setSharingEnabled(enabled);
      if (enabled && _pairingVisible) {
        await widget.directory.beginPairing();
        await _loadQr();
      }
      if (!enabled) setState(() => _pairingVisible = false);
    } catch (_) {
      // Directory stream/poll sonraki dogru state'i geri yazar.
    }
  }

  Future<void> _togglePairing() async {
    if (!_pairingVisible) {
      try {
        await widget.directory.beginPairing();
        await _loadQr();
        if (mounted) setState(() => _pairingVisible = true);
      } catch (_) {}
    } else {
      await widget.directory.endPairing();
      if (mounted) setState(() => _pairingVisible = false);
    }
  }

  // Kopyalama geri bildirimi — SnackBar Material kalintisi yerine settings
  // sayfasindaki inline etiket mekanizmasi: buton etiketi 1.6sn "Kopyalandı"
  // kalir. Iki kopya noktasi (internet erisimi butonu + kimlik ikonu) ayni
  // peerId'yi kopyaladigi icin tek bayrak yeterli.
  bool _copied = false;

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _disconnectAll() {
    unawaited(widget.directory.terminateAllHostConnections());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.directory,
      builder: (context, _) {
        final local = widget.directory.localInfo;
        final paired = widget.directory.hostClients;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(RifloSpacing.thisMacPadding),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: RifloSpacing.thisMacMaxWidth,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(S.thisMac, style: RifloTypography.pageTitle),
                  const SizedBox(height: RifloSpacing.thisMacSectionSpacing),
                  _HeroCard(local: local, onChanged: _sharingChanged),
                  if (local.activeSessions > 0) ...[
                    const SizedBox(height: RifloSpacingX.x14),
                    GlassCard(
                      radius: RifloRadius.banner,
                      tint: RifloColors.warning,
                      tintOpacity: RifloGlass.tintActiveBanner,
                      padding: const EdgeInsets.all(RifloSpacing.bannerPadding),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.warning_amber_rounded,
                            color: RifloColors.warning,
                          ),
                          const SizedBox(width: RifloSpacingX.x10),
                          Expanded(
                            child: Text(
                              S.controlledRemotely,
                              style: RifloTypography.calloutSemibold,
                            ),
                          ),
                          const SizedBox(width: RifloSpacingX.x10),
                          RifloButton(
                            label: S.disconnectAll,
                            destructive: true,
                            onPressed: _disconnectAll,
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (local.sharingEnabled) ...[
                    const SizedBox(height: RifloSpacing.thisMacSectionSpacing),
                    _PairingCard(
                      visible: _pairingVisible,
                      pin: local.pairingPin,
                      qrPayload: _qrPayload,
                      onToggle: _togglePairing,
                    ),
                    const SizedBox(height: RifloSpacing.thisMacSectionSpacing),
                    _InternetAccessCard(
                      peerId: local.peerId,
                      copied: _copied,
                      onCopy: () => _copy(local.peerId),
                    ),
                    const SizedBox(height: RifloSpacing.thisMacSectionSpacing),
                    _ClientsCard(devices: paired, directory: widget.directory),
                    const SizedBox(height: RifloSpacing.thisMacSectionSpacing),
                    _HostChatCard(directory: widget.directory),
                  ],
                  const SizedBox(height: RifloSpacing.thisMacSectionSpacing),
                  _HostOptionsCard(
                    directory: widget.directory,
                    peerId: local.peerId,
                    copied: _copied,
                    onCopy: () => _copy(local.peerId),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

IconData localDeviceIcon(String platform, String deviceName) {
  if (platform == 'windows') return Icons.desktop_windows_outlined;
  if (platform == 'macos') {
    return deviceName.toLowerCase().contains('macbook')
        ? Icons.laptop_mac
        : Icons.desktop_mac_outlined;
  }
  return Icons.computer_outlined;
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.local, required this.onChanged});
  final dynamic local;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = local.sharingEnabled as bool;
    final sessions = local.activeSessions as int;
    return Container(
      padding: const EdgeInsets.all(RifloSpacing.heroPadding),
      decoration: ShapeDecoration(
        shape: RifloRadius.shape(RifloRadius.hero)
            .copyWith(side: const BorderSide(color: RifloColors.glassBorder)),
        // macOS ThisMacView hero parity: accent ust-soldan beyaza dogru
        // (ters yon degil) — [accent 0.22/0.06, white 0.03] topLeading→bottomTrailing.
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            enabled
                ? RifloColors.accent.withValues(
                    alpha: RifloOpacityX.heroAccentRunning,
                  )
                : RifloColors.accent.withValues(
                    alpha: RifloOpacityX.heroAccentStopped,
                  ),
            Colors.white.withValues(alpha: RifloOpacityX.heroFillWhite),
          ],
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: RifloSpacingX.heroIconWidth,
            child: Icon(
              localDeviceIcon(
                local.platform as String,
                local.deviceName as String,
              ),
              size: RifloSpacingX.x42,
              color: RifloColors.accent.withValues(alpha: 0.9),
              weight: 100,
            ),
          ),
          const SizedBox(width: RifloSpacingX.x18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  local.deviceName as String,
                  style: RifloTypography.sheetTitle,
                ),
                const SizedBox(height: RifloSpacingX.x4),
                Row(
                  children: [
                    StatusDot(
                      size: RifloSpacingX.hostStatusDot,
                      pulsing: enabled,
                      color: enabled
                          ? RifloColors.online
                          : RifloColors.statusOff,
                    ),
                    const SizedBox(width: RifloSpacingX.x7),
                    Text(
                      sessions > 0
                          ? S.devicesConnected(sessions)
                          : enabled
                          ? S.readyForConnections
                          : S.remoteAccessOff,
                      style: RifloTypography.callout.copyWith(
                        color: RifloColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // macOS parity: buyuk labelsHidden toggle — ustunde etiket yok.
          RifloToggle(value: enabled, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _PairingCard extends StatelessWidget {
  const _PairingCard({
    required this.visible,
    required this.pin,
    required this.qrPayload,
    required this.onToggle,
  });
  final bool visible;
  final String pin;
  final String qrPayload;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return _SettingsStyleCard(
      title: S.addNewDevice,
      detail: S.addNewDeviceDetail,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!visible)
            RifloButton(
              label: S.showPairingCode,
              prominent: true,
              onPressed: onToggle,
            ),
          if (visible) ...[
            const SizedBox(height: RifloSpacingX.x18),
            // macOS ThisMacView pairing parity: QR solda, kod + aciklama
            // + kapatma aksiyonu sagda hizalanir (ortalanmis sutun degil).
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(RifloSpacingX.qrPadding),
                  decoration: ShapeDecoration(
                    shape: RifloRadius.shape(RifloRadius.qrBox),
                    color: RifloColorsX.qrBackground,
                  ),
                  child: qrPayload.isEmpty
                      ? const SizedBox(
                          width: RifloSpacingX.qrImageSize,
                          height: RifloSpacingX.qrImageSize,
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : QrImageView(
                          data: qrPayload,
                          size: RifloSpacingX.qrImageSize,
                          eyeStyle: const QrEyeStyle(
                            eyeShape: QrEyeShape.square,
                            color: RifloColorsX.qrForeground,
                          ),
                          dataModuleStyle: const QrDataModuleStyle(
                            dataModuleShape: QrDataModuleShape.square,
                            color: RifloColorsX.qrForeground,
                          ),
                        ),
                ),
                const SizedBox(width: RifloSpacingX.x26),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        pin.isEmpty ? '······' : pin,
                        style: RifloTypography.pairingCode.copyWith(
                          letterSpacing: 8,
                        ),
                      ),
                      const SizedBox(height: RifloSpacingX.x12),
                      Text(
                        S.pairingCodeRenewal,
                        style: RifloTypography.callout.copyWith(
                          color: RifloColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: RifloSpacingX.x12),
                      RifloButton(label: S.done, onPressed: onToggle),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _InternetAccessCard extends StatelessWidget {
  const _InternetAccessCard({
    required this.peerId,
    required this.copied,
    required this.onCopy,
  });
  final String peerId;
  final bool copied;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    return _SettingsStyleCard(
      title: S.connectFromOtherNetwork,
      detail: S.internetAccessDetail,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            S.remoteIdentityInstructions,
            style: RifloTypography.callout.copyWith(
              color: RifloColors.textSecondary,
            ),
          ),
          const SizedBox(height: RifloSpacingX.x10),
          SelectableText(
            peerId,
            style: RifloTypography.mono.copyWith(
              fontSize: 11,
              color: RifloColors.textPrimary,
            ),
          ),
          const SizedBox(height: RifloSpacingX.x8),
          RifloButton(
            label: copied ? S.copied : S.copyIdentity,
            onPressed: peerId.isEmpty ? null : onCopy,
          ),
        ],
      ),
    );
  }
}

class _ClientsCard extends StatelessWidget {
  const _ClientsCard({required this.devices, required this.directory});
  final List<RifloDevice> devices;
  final RifloDirectory directory;

  Future<void> _setAccess(
    BuildContext context,
    RifloDevice device,
    bool allow,
  ) async {
    if (allow) {
      final confirmed = await showRifloConfirmDialog(
        context,
        title: S.confirmUnattended,
        message: S.unattendedWarning(device.displayName),
        confirmLabel: S.allow,
      );
      if (confirmed != true || !context.mounted) return;
    }
    try {
      await directory.setPeerUnattended(device.id, allow);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(S.settingsSaveFailed)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return _SettingsStyleCard(
      title: S.devicesCanConnect,
      detail: S.devicesCanConnectDetail,
      child: devices.isEmpty
          ? Text(
              S.noPairedDevices,
              style: RifloTypography.callout.copyWith(
                color: RifloColors.textSecondary,
              ),
            )
          : Column(
              children: [
                for (final device in devices)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      children: [
                        Icon(device.icon, color: RifloColors.accent, size: 18),
                        const SizedBox(width: RifloSpacingX.x10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                device.displayName,
                                style: RifloTypography.body,
                              ),
                              Text(
                                directory.allowsWithoutApproval(device.id)
                                    ? S.unattendedAllowed
                                    : S.approvalRequired,
                                style: RifloTypography.callout,
                              ),
                            ],
                          ),
                        ),
                        StatusDot(
                          color: device.isOnline
                              ? RifloColors.online
                              : RifloColors.statusOff,
                          size: 6,
                        ),
                        PopupMenuButton<bool>(
                          tooltip: S.deviceActions,
                          icon: const Icon(Icons.more_horiz),
                          onSelected: (allow) =>
                              unawaited(_setAccess(context, device, allow)),
                          itemBuilder: (_) => [
                            if (directory.allowsWithoutApproval(device.id))
                              PopupMenuItem(
                                value: false,
                                child: Text(S.askApproval),
                              )
                            else
                              PopupMenuItem(
                                value: true,
                                child: Text(S.allowUnattended),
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

class _HostOptionsCard extends StatelessWidget {
  const _HostOptionsCard({
    required this.directory,
    required this.peerId,
    required this.copied,
    required this.onCopy,
  });
  final RifloDirectory directory;
  final String peerId;
  final bool copied;
  final VoidCallback onCopy;

  void _update(
    BuildContext context,
    Future<void> Function(bool enabled) update,
    bool enabled,
  ) {
    unawaited(
      update(enabled).catchError((Object _) async {
        await directory.refreshHostSettings();
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(S.settingsSaveFailed)));
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = directory.hostSettings;
    final isWindows = directory.localInfo.platform == 'windows';
    return _SettingsStyleCard(
      title: S.options,
      child: Column(
        children: [
          if (isWindows)
            _option(
              S.startAtBoot,
              S.startAtBootDetail,
              settings.startAtBoot,
              (v) => _update(context, directory.setStartAtBoot, v),
            ),
          // lockOnSessionEnd legacy winapp'ta implemente degildi; calismayan
          // parity vaadi yerine toggle bilincli olarak kaldirildi.
          if (isWindows) ...[
            _option(
              S.blankDuringSessions,
              S.blankDuringSessionsDetail,
              settings.privacyShield,
              (v) => _update(context, directory.setPrivacyShield, v),
            ),
            _option(
              S.keepAwake,
              S.keepAwakeDetail,
              settings.keepAwake,
              (v) => _update(context, directory.setKeepAwake, v),
            ),
          ],
          const Divider(height: 24, color: RifloColorsX.hairline),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(S.deviceIdentity, style: RifloTypography.headline),
                    const SizedBox(height: RifloSpacingX.x4),
                    SelectableText(
                      peerId.isEmpty ? S.identityWhenEnabled : peerId,
                      style: RifloTypography.mono.copyWith(
                        fontSize: 10,
                        color: RifloColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: peerId.isEmpty ? null : onCopy,
                // Inline kopyalama geri bildirimi — ikon kisa sureligine
                // check'e doner (settings'in etiket mekanizmasinin ikon
                // esdegeri); SnackBar kullanilmaz.
                icon: Icon(
                  copied ? Icons.check_rounded : Icons.copy_rounded,
                  size: 17,
                ),
                color: copied ? RifloColors.online : RifloColors.textSecondary,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _option(
    String title,
    String? detail,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: RifloTypography.body),
                if (detail != null)
                  Text(
                    detail,
                    style: RifloTypography.caption.copyWith(
                      color: RifloColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          RifloToggle(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _SettingsStyleCard extends StatelessWidget {
  const _SettingsStyleCard({
    required this.title,
    required this.child,
    this.detail,
  });
  final String title;
  final String? detail;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(RifloSpacing.settingsCardPadding),
      decoration: ShapeDecoration(
        shape: RifloRadius.shape(RifloRadius.card)
            .copyWith(side: const BorderSide(color: RifloColorsX.hairline)),
        color: RifloColors.settingsCardFill,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: RifloTypography.sectionHeader),
          if (detail != null) ...[
            const SizedBox(height: RifloSpacingX.x6),
            Text(
              detail!,
              style: RifloTypography.callout.copyWith(
                color: RifloColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: RifloSpacingX.settingsContentSpacing),
          child,
        ],
      ),
    );
  }
}

/// Host tarafi sohbet karti — apple menu cubugu "Sohbet… (N yeni)" parity'si.
/// Uzak istemciden gelen mesajlar [RifloDirectory.hostChat]'e duser; panel
/// client sohbetiyle ayni ChatPanel'i kullanir. Rozet okunmamis sayisi
/// sidebar'daki Bu Mac satirinda da gorunur.
class _HostChatCard extends StatelessWidget {
  const _HostChatCard({required this.directory});
  final RifloDirectory directory;

  @override
  Widget build(BuildContext context) {
    final unread = directory.hostChat.unread;
    final hasSessions = directory.localInfo.activeSessions > 0;
    return _SettingsStyleCard(
      title: S.chat,
      detail: S.hostChatDetail,
      child: Row(
        children: [
          RifloButton(
            label: S.openChat,
            prominent: true,
            onPressed: () => showGlassPopover(
              context,
              width: 340,
              child: ChatPanel(controller: directory.hostChat),
            ),
          ),
          const SizedBox(width: RifloSpacingX.x10),
          if (unread > 0) ...[
            ChatBadge(count: unread),
            const SizedBox(width: RifloSpacingX.x6),
            Text(
              S.newMessages(unread),
              style: RifloTypography.callout.copyWith(
                color: RifloColors.textSecondary,
              ),
            ),
          ] else if (!hasSessions) ...[
            Expanded(
              child: Text(
                S.chatRequiresActiveSession,
                style: RifloTypography.callout.copyWith(
                  color: RifloColors.textTertiary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

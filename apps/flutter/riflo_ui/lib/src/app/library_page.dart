import 'package:material_ui/material_ui.dart';

import '../data/device_directory.dart';
import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'pairing_sheet.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.directory,
    required this.onOpenDevice,
  });
  final RifloDirectory directory;
  final ValueChanged<RifloDevice> onOpenDevice;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  String _filter = 'all';

  Future<void> _open(RifloDevice device) async {
    if (!device.isPaired) {
      final paired = await showPairingSheet(context, widget.directory, device);
      if (mounted && paired == true) widget.onOpenDevice(device);
      return;
    }
    widget.onOpenDevice(device);
  }

  Future<void> _wake(RifloDevice device) async {
    try {
      await widget.directory.wake(device);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(S.wakePacketSent)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(S.wakeUnavailable(error))));
    }
  }

  Future<void> _confirmForget(RifloDevice device) async {
    final yes = await showRifloConfirmDialog(
      context,
      title: S.forgetDeviceTitle,
      message: S.forgetDeviceMessage(device.displayName),
      confirmLabel: S.forget,
    );
    if (yes == true) await widget.directory.forget(device);
  }

  List<RifloDevice> _filtered(List<RifloDevice> input) {
    return input
        .where(
          (device) => switch (_filter) {
            'online' => device.isOnline,
            'mac' => device.platform == DevicePlatform.mac,
            'windows' => device.platform == DevicePlatform.windows,
            _ => true,
          },
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.directory,
      builder: (context, _) {
        final pairedAll = widget.directory.pairedDevices;
        final nearby = widget.directory.nearbyDevices
            .where((d) => d.isOnline)
            .toList(growable: false);
        final paired = _filtered(pairedAll);
        final libraryEmpty = pairedAll.isEmpty && nearby.isEmpty;
        final discovery = widget.directory.discoveryStatus;
        final filterEmpty = pairedAll.isNotEmpty && paired.isEmpty;
        final pairedOnlineCount = pairedAll
            .where((device) => device.isOnline)
            .length;

        if (widget.directory.status == DirectoryStatus.starting) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(height: RifloSpacingX.x12),
                Text(
                  S.rifloStarting,
                  style: RifloTypography.body.copyWith(
                    color: RifloColors.textSecondary,
                  ),
                ),
              ],
            ),
          );
        }
        if (widget.directory.status == DirectoryStatus.failed) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: GlassCard(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      color: RifloColors.danger,
                      size: 28,
                    ),
                    const SizedBox(height: RifloSpacingX.x12),
                    Text(
                      S.rifloCouldNotStart,
                      style: RifloTypography.sectionHeader,
                    ),
                    if (widget.directory.failureMessage.isNotEmpty) ...[
                      const SizedBox(height: RifloSpacingX.x6),
                      Text(
                        widget.directory.failureMessage,
                        textAlign: TextAlign.center,
                        style: RifloTypography.caption.copyWith(
                          color: RifloColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 640;
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                compact
                    ? RifloSpacing.libraryPaddingHCompact
                    : RifloSpacing.libraryPaddingH,
                compact
                    ? RifloSpacing.libraryPaddingTopCompact
                    : RifloSpacing.libraryPaddingTop,
                compact
                    ? RifloSpacing.libraryPaddingHCompact
                    : RifloSpacing.libraryPaddingH,
                RifloSpacing.libraryPaddingBottom,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: RifloSpacing.libraryMaxWidth,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: Wrap(
                          spacing: 20,
                          runSpacing: 12,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Semantics(
                                  header: true,
                                  child: Text(
                                    S.yourDevices,
                                    style: compact
                                        ? RifloTypographyX.pageTitleCompact
                                        : RifloTypography.pageTitle,
                                  ),
                                ),
                                if (!libraryEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    librarySummaryText(
                                      pairedCount: pairedAll.length,
                                      pairedOnlineCount: pairedOnlineCount,
                                      nearbyOnlineCount: nearby.length,
                                    ),
                                    style: RifloTypography.body.copyWith(
                                      color: RifloColors.cardSubtitle,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            RemoteEntryCard(
                              onPressed: () => showConnectByIdentitySheet(
                                context,
                                widget.directory,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!widget.directory.localInfo.sharingEnabled) ...[
                        const SizedBox(height: RifloSpacingX.x18),
                        SharingPromptCard(
                          onPressed: () =>
                              widget.directory.setSharingEnabled(true),
                        ),
                      ],
                      const SizedBox(
                        height: RifloSpacing.librarySectionSpacing,
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (pairedAll.isNotEmpty) ...[
                            Wrap(
                              spacing: 16,
                              runSpacing: 8,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  S.savedDevices,
                                  style: RifloTypography.sectionHeader,
                                ),
                                FilterBar(
                                  selected: _filter,
                                  onChanged: (value) =>
                                      setState(() => _filter = value),
                                ),
                              ],
                            ),
                            const SizedBox(height: RifloSpacingX.x14),
                          ],
                          if (pairedAll.isNotEmpty)
                            // Filtre degisiminde grid aninda swap olmaz —
                            // snappy crossfade. Key yalniz filtre+empty
                            // durumunu tasir; cihaz verisi degisimleri
                            // (online/offline) animasyon tetiklemez.
                            AnimatedSwitcher(
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero
                                  : RifloMotion.snappyFast,
                              child: filterEmpty
                                  ? KeyedSubtree(
                                      key: ValueKey('filter-empty-$_filter'),
                                      child: SizedBox(
                                        height:
                                            RifloSpacingX.filterEmptyMinHeight,
                                        child: Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                S.noDevicesInFilter,
                                                style: RifloTypography.body
                                                    .copyWith(
                                                      color: RifloColors
                                                          .textSecondary,
                                                    ),
                                              ),
                                              TextButton(
                                                onPressed: () => setState(
                                                  () => _filter = 'all',
                                                ),
                                                child: Text(S.showAllDevices),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    )
                                  : KeyedSubtree(
                                      key: ValueKey('grid-$_filter'),
                                      child: _DeviceGrid(
                                        devices: paired,
                                        activeSessionIds: widget
                                            .directory
                                            .activeClientSessionIds,
                                        onOpen: _open,
                                        onWake: _wake,
                                        onForget: _confirmForget,
                                      ),
                                    ),
                            ),
                          if (pairedAll.isNotEmpty) const SizedBox(height: 24),
                          _NearbySection(
                            status: discovery,
                            devices: nearby,
                            onPair: _open,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _NearbySection extends StatelessWidget {
  const _NearbySection({
    required this.status,
    required this.devices,
    required this.onPair,
  });

  final DiscoveryStatus status;
  final List<RifloDevice> devices;
  final ValueChanged<RifloDevice> onPair;

  @override
  Widget build(BuildContext context) {
    final unavailable = status == DiscoveryStatus.unavailable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(S.nearbyDevices, style: RifloTypography.sectionHeader),
        ),
        const SizedBox(height: 12),
        DecoratedBox(
          decoration: BoxDecoration(
            color: RifloColors.workspacePanelBottom,
            border: Border.all(color: RifloColors.workspaceBorder),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (status == DiscoveryStatus.browsing)
                      const ScanningPulse()
                    else
                      Icon(
                        unavailable ? Icons.wifi_off : Icons.radar,
                        size: 16,
                        color: unavailable
                            ? RifloColors.warning
                            : RifloColors.cyan,
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(switch (status) {
                        DiscoveryStatus.starting => S.discoveryStarting,
                        DiscoveryStatus.browsing => S.scanningNetwork,
                        DiscoveryStatus.unavailable => S.discoveryUnavailable,
                      }, style: RifloTypography.calloutSemibold),
                    ),
                  ],
                ),
                if (devices.isEmpty || unavailable) ...[
                  const SizedBox(height: 8),
                  Text(
                    unavailable ? S.discoveryUnavailableHint : S.discoveryHint,
                    style: RifloTypography.callout.copyWith(
                      color: RifloColors.cardSubtitle,
                    ),
                  ),
                ],
                if (!unavailable && devices.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 10.0;
                      final width = constraints.maxWidth;
                      final scale =
                          MediaQuery.textScalerOf(context).scale(16) / 16;
                      final minWidth = 220 * scale.clamp(1.0, 2.0);
                      final columns = ((width + gap) / (minWidth + gap))
                          .floor()
                          .clamp(1, devices.length);
                      final tileWidth = (width - gap * (columns - 1)) / columns;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final device in devices)
                            SizedBox(
                              key: ValueKey(device.id),
                              width: tileWidth.clamp(0.0, 380.0),
                              child: NearbyPill(
                                device: device,
                                onPressed: () => onPair(device),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DeviceGrid extends StatelessWidget {
  const _DeviceGrid({
    required this.devices,
    required this.onOpen,
    required this.onWake,
    required this.onForget,
    required this.activeSessionIds,
  });
  final List<RifloDevice> devices;
  final Set<String> activeSessionIds;
  final ValueChanged<RifloDevice> onOpen;
  final ValueChanged<RifloDevice> onWake;
  final ValueChanged<RifloDevice> onForget;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        const spacing = 16.0;
        final columns =
            ((width + spacing) / (RifloSpacing.gridMinCardWidth + spacing))
                .floor()
                .clamp(1, 6);
        final cardWidth = ((width - (columns - 1) * spacing) / columns).clamp(
          0.0,
          RifloSpacing.gridMaxCardWidth,
        );
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final device in devices)
              SizedBox(
                key: ValueKey(device.id),
                width: cardWidth,
                child: DeviceCard(
                  device: device,
                  inSession: activeSessionIds.contains(device.id),
                  onPressed: () => onOpen(device),
                  onWake: !device.isOnline && device.canWake
                      ? () => onWake(device)
                      : null,
                  onForget: device.isPaired ? () => onForget(device) : null,
                ),
              ),
          ],
        );
      },
    );
  }
}

class RemoteEntryCard extends StatelessWidget {
  const RemoteEntryCard({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.qr_code_scanner_rounded, size: 19),
      label: Text(S.connectById),
      style: FilledButton.styleFrom(
        backgroundColor: RifloColors.cyan,
        foregroundColor: RifloColors.sidebarBase,
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

class SharingPromptCard extends StatelessWidget {
  const SharingPromptCard({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      tint: RifloColors.accent,
      tintOpacity: RifloGlass.tintSharingPrompt,
      padding: const EdgeInsets.all(RifloSpacing.sharingPromptPadding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inline =
              constraints.maxWidth >= 580 &&
              MediaQuery.textScalerOf(context).scale(16) <= 18;
          final description = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.ios_share, color: RifloColors.accent),
              const SizedBox(width: RifloSpacingX.x14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(S.sharingPromptTitle, style: RifloTypography.headline),
                    const SizedBox(height: RifloSpacingX.x4),
                    Text(
                      S.sharingPromptDetail,
                      style: RifloTypography.body.copyWith(
                        color: RifloColors.cardSubtitle,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final action = RifloButton(
            label: S.turnOnRemoteAccess,
            prominent: true,
            onPressed: onPressed,
          );
          return inline
              ? Row(
                  children: [
                    Expanded(child: description),
                    const SizedBox(width: 12),
                    action,
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [description, const SizedBox(height: 12), action],
                );
        },
      ),
    );
  }
}

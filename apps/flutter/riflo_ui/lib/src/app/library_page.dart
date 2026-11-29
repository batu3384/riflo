import 'dart:async';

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

  // Tarama mikro-gostergesi — discovery hic durmadigi icin "tarama aktif"
  // kalici sinyal degildir. Gosterge sayfa acilisinda directory ready olduktan
  // sonraki ilk-tarama penceresini (RifloMotion.scanWindow) temsil eder;
  // pencerenin dogrulugu: bu surede mDNS browse gercekten aktif ve ilk
  // yanitlar henuz oturmus olmayabilir. Sayfa-state'i ziyaret kapsamlidir.
  bool _scanning = false;
  bool _scanWindowStarted = false;
  Timer? _scanTimer;

  @override
  void initState() {
    super.initState();
    widget.directory.addListener(_syncScanWindow);
    _syncScanWindow();
  }

  void _syncScanWindow() {
    if (_scanWindowStarted ||
        widget.directory.status != DirectoryStatus.ready) {
      return;
    }
    _scanWindowStarted = true;
    _scanning = true;
    _scanTimer = Timer(RifloMotion.scanWindow, () {
      if (!mounted) return;
      setState(() => _scanning = false);
    });
  }

  @override
  void dispose() {
    _scanTimer?.cancel();
    widget.directory.removeListener(_syncScanWindow);
    super.dispose();
  }

  Future<void> _open(RifloDevice device) async {
    if (!device.isPaired) {
      final paired = await showPairingSheet(context, widget.directory, device);
      if (paired == true) widget.onOpenDevice(device);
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
        final compact = MediaQuery.sizeOf(context).width < 760;
        final pairedAll = widget.directory.pairedDevices;
        final nearbyOnlineAll = widget.directory.nearbyDevices
            .where((d) => d.isOnline)
            .toList(growable: false);
        final nearby = _filtered(nearbyOnlineAll);
        final paired = _filtered(pairedAll);
        final libraryEmpty = pairedAll.isEmpty && nearbyOnlineAll.isEmpty;
        final filterEmpty = !libraryEmpty && nearby.isEmpty && paired.isEmpty;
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
                    minHeight: constraints.maxHeight - 40,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        S.yourDevices,
                        style: compact
                            ? RifloTypographyX.pageTitleCompact
                            : RifloTypography.pageTitle,
                      ),
                      const SizedBox(height: RifloSpacingX.x6),
                      // macOS LibraryView header parity: ozet satirindan once
                      // durum noktasi (online varsa yesil nefesli).
                      Row(
                        children: [
                          StatusDot(
                            size: 8,
                            pulsing: pairedOnlineCount > 0,
                            color: pairedOnlineCount > 0
                                ? RifloColors.online
                                : RifloColors.statusOff,
                          ),
                          const SizedBox(width: RifloSpacingX.x8),
                          Flexible(
                            child: Text(
                              librarySummaryText(
                                pairedCount: pairedAll.length,
                                pairedOnlineCount: pairedOnlineCount,
                                nearbyOnlineCount: nearbyOnlineAll.length,
                              ),
                              style: RifloTypography.body.copyWith(
                                color: RifloColors.textSecondary,
                              ),
                            ),
                          ),
                          // Tarama mikro-gostergesi — ilk-tarama penceresinde
                          // (scanWindow) gorunur, sonra fade ile kaybolur.
                          // Bos kutuphanede buyuk radar ayni mesaji tasidigi
                          // icin burada yalniz icerik varken anlamli.
                          AnimatedOpacity(
                            opacity: _scanning ? 1 : 0,
                            duration: RifloMotion.snappy,
                            child: const Padding(
                              padding: EdgeInsets.only(
                                left: RifloSpacingX.x8,
                              ),
                              child: ScanningPulse(),
                            ),
                          ),
                        ],
                      ),
                      // macOS LibraryView siralama parity: header → paylasim
                      // banner'i → remote entry → icerik. Banner sayfanin
                      // sonunda degil, baslik altinda gorunur.
                      if (!widget.directory.localInfo.sharingEnabled) ...[
                        const SizedBox(height: RifloSpacingX.x18),
                        SharingPromptCard(
                          onPressed: () =>
                              widget.directory.setSharingEnabled(true),
                        ),
                      ],
                      const SizedBox(height: RifloSpacingX.x18),
                      RemoteEntryCard(
                        onPressed: () => showConnectByIdentitySheet(
                          context,
                          widget.directory,
                        ),
                      ),
                      const SizedBox(
                        height: RifloSpacing.librarySectionSpacing,
                      ),
                      // Bos-durum kapisi: radar minimum gorunum suresiyle
                      // korunur; icerik gecisi crossfade. Paired cihazlarla
                      // acilan sayfada kapi hic devreye girmez.
                      EmptyStateGate(
                        empty: libraryEmpty,
                        emptyChild: const Padding(
                          padding: EdgeInsets.only(top: 38),
                          child: EmptyLibraryState(),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (nearby.isNotEmpty) ...[
                              const SizedBox(height: RifloSpacingX.x18),
                              SectionHeader(
                                title: S.foundNearby,
                                detail: S.tapToPair,
                              ),
                              const SizedBox(height: RifloSpacingX.x10),
                              Wrap(
                                spacing: RifloSpacingX.x10,
                                runSpacing: RifloSpacingX.x10,
                                children: [
                                  for (final device in nearby)
                                    NearbyPill(
                                      device: device,
                                      onPressed: () => _open(device),
                                    ),
                                ],
                              ),
                            ],
                            if (pairedAll.isNotEmpty) ...[
                              const SizedBox(
                                height: RifloSpacing.librarySectionSpacing,
                              ),
                              // macOS LibraryView parity: filtre chipleri
                              // "Kayıtlı cihazlar" baslik satirinin icinde,
                              // dar duzende alta kayar.
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: SectionHeader(
                                      title: S.savedDevices,
                                    ),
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
                            if (pairedAll.isNotEmpty || filterEmpty)
                              // Filtre degisiminde grid aninda swap olmaz —
                              // snappy crossfade. Key yalniz filtre+empty
                              // durumunu tasir; cihaz verisi degisimleri
                              // (online/offline) animasyon tetiklemez.
                              AnimatedSwitcher(
                                duration: RifloMotion.snappy,
                                child: filterEmpty
                                    ? KeyedSubtree(
                                        key: ValueKey(
                                          'filter-empty-$_filter',
                                        ),
                                        child: SizedBox(
                                          height: RifloSpacingX
                                              .filterEmptyMinHeight,
                                          child: Center(
                                            child: Column(
                                              mainAxisSize:
                                                  MainAxisSize.min,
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
                                                  child: Text(
                                                    S.showAllDevices,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      )
                                    : KeyedSubtree(
                                        key: ValueKey('grid-$_filter'),
                                        child: _DeviceGrid(
                                          compact: compact,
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
                          ],
                        ),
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

class _DeviceGrid extends StatelessWidget {
  const _DeviceGrid({
    required this.devices,
    required this.compact,
    required this.onOpen,
    required this.onWake,
    required this.onForget,
    required this.activeSessionIds,
  });
  final List<RifloDevice> devices;
  final Set<String> activeSessionIds;
  final bool compact;
  final ValueChanged<RifloDevice> onOpen;
  final ValueChanged<RifloDevice> onWake;
  final ValueChanged<RifloDevice> onForget;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return Column(
        children: [
          for (final device in devices)
            Padding(
              padding: const EdgeInsets.only(
                bottom: RifloSpacing.gridSpacingCompact,
              ),
              child: AspectRatio(
                aspectRatio: RifloSpacingX.previewAspect,
                child: DeviceCard(
                  device: device,
                  compact: true,
                  inSession: activeSessionIds.contains(device.id),
                  onPressed: () => onOpen(device),
                  onWake: !device.isOnline && device.canWake
                      ? () => onWake(device)
                      : null,
                  onForget: device.isPaired ? () => onForget(device) : null,
                ),
              ),
            ),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final spacing = RifloSpacing.gridSpacing;
        final columns =
            ((width + spacing) / (RifloSpacing.gridMinCardWidth + spacing))
                .floor()
                .clamp(1, 6);
        // macOS LazyVGrid adaptive(270...380) parity: kart genisligi
        // maksimumu asmaz — tek kart satiri komple esnetilmez.
        final cardWidth = ((width - (columns - 1) * spacing) / columns).clamp(
          0.0,
          RifloSpacing.gridMaxCardWidth,
        );
        final cardHeight = cardWidth / RifloSpacingX.previewAspect;
        // Grid hucreleri cross-axis'i doldurur — kart genisligi cap'lenmis
        // oldugunda grid'in kendisi daraltilir, boylece hucre olcusu kart
        // olcusune esitlenir (macOS adaptive grid sola yasli).
        final gridWidth = columns * cardWidth + (columns - 1) * spacing;
        return SizedBox(
          width: gridWidth,
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: devices.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: spacing,
              crossAxisSpacing: spacing,
              childAspectRatio: cardWidth / cardHeight,
            ),
            itemBuilder: (context, index) {
              final device = devices[index];
              return DeviceCard(
                device: device,
                inSession: activeSessionIds.contains(device.id),
                onPressed: () => onOpen(device),
                onForget: device.isPaired ? () => onForget(device) : null,
              );
            },
          ),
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
    return GlassPressable(
      onPressed: onPressed,
      radius: RifloRadius.remoteEntry,
      padding: const EdgeInsets.all(RifloSpacing.remoteEntryPadding),
      child: Row(
        children: [
          GlassCircle(
            size: 40,
            child: ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: (rect) => const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: RifloColors.brandGradientColors,
              ).createShader(rect),
              child: const Icon(Icons.language, size: 19),
            ),
          ),
          const SizedBox(width: RifloSpacingX.x12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(S.connectOtherNetwork, style: RifloTypography.headline),
                const SizedBox(height: 2),
                Text(
                  S.connectOtherNetworkDetail,
                  style: RifloTypography.caption.copyWith(
                    color: RifloColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: RifloColors.textSecondary),
        ],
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
      child: Row(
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
                  style: RifloTypography.caption.copyWith(
                    color: RifloColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: RifloSpacingX.x12),
          RifloButton(
            label: S.turnOnRemoteAccess,
            prominent: true,
            onPressed: onPressed,
          ),
        ],
      ),
    );
  }
}

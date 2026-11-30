import 'package:material_ui/material_ui.dart';

import '../data/device_directory.dart';
import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'chat_panel.dart';
import 'library_page.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';
import 'session_page.dart';
import 'settings_page.dart';
import 'this_device_page.dart';
import 'window_chrome.dart';

class RifloShell extends StatefulWidget {
  const RifloShell({super.key, required this.directory});
  final RifloDirectory directory;

  @override
  State<RifloShell> createState() => _RifloShellState();
}

class _RifloShellState extends State<RifloShell> {
  int _section = 0;
  RifloDevice? _sessionDevice;

  void _openDevice(RifloDevice device) {
    setState(() => _sessionDevice = device);
  }

  void _closeDeviceSession(RifloDevice device) {
    widget.directory.setClientSessionActive(device.id, false);
    setState(() => _sessionDevice = null);
  }

  @override
  Widget build(BuildContext context) {
    final device = _sessionDevice;
    return ApprovalRequestOverlay(
      directory: widget.directory,
      child: device == null
          ? _buildWorkspace(context)
          : WindowsCaptionOverlay(
              stripColor: RifloColors.sessionBlack,
              child: RemoteSessionPage(
                key: ValueKey(device.id),
                device: device,
                onClose: () => _closeDeviceSession(device),
                onVideoReadyChanged: (ready) =>
                    widget.directory.setClientSessionActive(device.id, ready),
                clipboardEnabled: widget.directory.hostSettings.clipboardSync,
                clipboardEnabledProvider: () =>
                    widget.directory.hostSettings.clipboardSync,
              ),
            ),
    );
  }

  Widget _buildWorkspace(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Row(
        children: [
          RifloSidebar(
            directory: widget.directory,
            selected: _section,
            onSelected: (value) => setState(() => _section = value),
          ),
          Expanded(
            // Caption strip yalniz content bolgesinde cizilir; sidebar macOS
            // referansindaki gibi tam yukseklikte kalir. Strip marka tekrari
            // tasimaz — tek brand yuzeyi sidebar'daki Riflo header'idir.
            child: WindowsCaptionOverlay(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const AmbientMeshBackground(),
                  switch (_section) {
                    0 => LibraryPage(
                      directory: widget.directory,
                      onOpenDevice: _openDevice,
                    ),
                    1 => ThisDevicePage(directory: widget.directory),
                    _ => SettingsPage(directory: widget.directory),
                  },
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ApprovalRequestOverlay extends StatelessWidget {
  const ApprovalRequestOverlay({
    super.key,
    required this.directory,
    required this.child,
  });
  final RifloDirectory directory;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: directory,
      child: child,
      builder: (context, content) {
        final request = directory.pendingApproval;
        final blocking = request != null;
        return Stack(
          fit: StackFit.expand,
          children: [
            ExcludeFocus(
              excluding: blocking,
              child: ExcludeSemantics(
                excluding: blocking,
                child: AbsorbPointer(absorbing: blocking, child: content),
              ),
            ),
            if (request != null)
              ColoredBox(
                color: const Color(0xB3000000),
                child: FocusScope(
                  key: ValueKey(request.id),
                  autofocus: true,
                  child: Dialog(
                    backgroundColor: RifloColors.workspacePanelBottom,
                    insetPadding: const EdgeInsets.all(16),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 390),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.privacy_tip_outlined,
                              color: RifloColors.warning,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              S.connectionRequest,
                              style: RifloTypography.sectionHeader,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              S.connectionRequestDetail(
                                request.name.isNotEmpty
                                    ? request.name
                                    : String.fromCharCodes(
                                        request.peerId.runes.take(12),
                                      ),
                              ),
                              style: RifloTypography.body.copyWith(
                                color: RifloColors.cardSubtitle,
                              ),
                            ),
                            const SizedBox(height: 20),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  RifloButton(
                                    label: S.deny,
                                    onPressed: () => directory.resolveApproval(
                                      request,
                                      false,
                                    ),
                                  ),
                                  RifloButton(
                                    label: S.allow,
                                    prominent: true,
                                    onPressed: () => directory.resolveApproval(
                                      request,
                                      true,
                                    ),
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
          ],
        );
      },
    );
  }
}

class RifloSidebar extends StatelessWidget {
  const RifloSidebar({
    super.key,
    required this.directory,
    required this.selected,
    required this.onSelected,
  });
  final RifloDirectory directory;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: directory,
      builder: (context, _) {
        final sharing = directory.localInfo.sharingEnabled;
        final active = directory.localInfo.activeSessions;
        return Container(
          width: RifloSpacing.sidebarWidthIdeal,
          decoration: const BoxDecoration(
            border: Border(
              right: BorderSide(color: RifloColors.workspaceBorder),
            ),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                RifloColors.workspacePanelTop,
                RifloColors.workspaceRail,
              ],
              stops: [0, 0.32],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: RifloSpacing.sidebarPaddingH,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 22),
                  const Row(
                    children: [
                      BrandMark(size: 36),
                      SizedBox(width: RifloSpacingX.x10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Riflo',
                            style: TextStyle(
                              fontFamily: 'Inter',
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: RifloColors.textBright,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 26),
                  SidebarItem(
                    index: 0,
                    selected: selected,
                    icon: Icons.devices_other,
                    selectedIcon: Icons.devices,
                    title: S.navDevices,
                    onSelected: onSelected,
                  ),
                  const SizedBox(height: RifloSpacing.sidebarSectionSpacing),
                  SidebarItem(
                    index: 1,
                    selected: selected,
                    icon: Icons.desktop_windows_outlined,
                    selectedIcon: Icons.desktop_windows,
                    title: S.navThisMac,
                    onSelected: onSelected,
                    // macOS MainWindow parity: host durum noktasi Bu Mac
                    // satirinin trailing'inde — ayri alt durum cubugu yok.
                    trailingDot: active > 0
                        ? RifloColors.warning
                        : sharing
                        ? RifloColors.online
                        : RifloColors.statusOffDim,
                    // apple menu cubugu "Sohbet… (N yeni)" parity'si — kullanici
                    // baska sekmedeyken gelen mesaj gorunmez kalmaz.
                    badgeCount: directory.hostChat.unread,
                  ),
                  const SizedBox(height: RifloSpacing.sidebarSectionSpacing),
                  SidebarItem(
                    index: 2,
                    selected: selected,
                    icon: Icons.settings_outlined,
                    selectedIcon: Icons.settings,
                    title: S.navSettings,
                    onSelected: onSelected,
                  ),
                  const Spacer(),
                  const SizedBox(height: 14),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class SidebarItem extends StatefulWidget {
  const SidebarItem({
    super.key,
    required this.index,
    required this.selected,
    required this.icon,
    required this.title,
    required this.onSelected,
    this.selectedIcon,
    this.trailingDot,
    this.badgeCount,
  });
  final int index;
  final int selected;
  final IconData icon;

  /// macOS `.fill` symbol varyanti parity'si — seciliyken dolgulu ikon.
  final IconData? selectedIcon;
  final String title;
  final ValueChanged<int> onSelected;

  /// macOS Bu Mac satiri trailing host durum noktasi.
  final Color? trailingDot;

  /// Okunmamis host sohbet rozeti — 0/null gosterilmez.
  final int? badgeCount;

  @override
  State<SidebarItem> createState() => _SidebarItemState();
}

class _SidebarItemState extends State<SidebarItem> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final isSelected = widget.index == widget.selected;
    final color = isSelected
        ? RifloColors.textBright
        : RifloColors.sidebarIdleText;
    // macOS MainWindow sidebarButton: secili kapsul accent 0.22 dolgu +
    /// accent→cyan gradyan hairline kenarlik; metin callout medium/semibold.
    final shape = RifloRadius.shape(RifloRadius.control);
    return Semantics(
      selected: isSelected,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Pressable(
          onPressed: () => widget.onSelected(widget.index),
          child: AnimatedContainer(
            duration: RifloMotion.snappy,
            constraints: const BoxConstraints(
              minHeight: RifloSpacing.sidebarItemMinHeight,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: RifloSpacing.sidebarItemPaddingH,
            ),
            decoration: ShapeDecoration(
              shape: isSelected
                  ? shape.copyWith(
                      side: BorderSide(
                        color: RifloColors.accent.withValues(
                          alpha: RifloOpacityX.sidebarSelectionEdgeA,
                        ),
                      ),
                    )
                  : shape,
              color: isSelected
                  ? RifloColors.accent.withValues(
                      alpha: RifloOpacityX.sidebarSelectionFill,
                    )
                  : _hovering
                  ? RifloColors.inputFill
                  : Colors.transparent,
            ),
            child: Row(
              children: [
                Icon(
                  isSelected
                      ? (widget.selectedIcon ?? widget.icon)
                      : widget.icon,
                  size: 15,
                  color: isSelected ? RifloColors.accent : color,
                ),
                const SizedBox(width: RifloSpacing.sidebarItemSpacing),
                Expanded(
                  child: Text(
                    widget.title,
                    style: RifloTypography.callout.copyWith(
                      color: color,
                      fontWeight: isSelected
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if ((widget.badgeCount ?? 0) > 0) ...[
                  ChatBadge(count: widget.badgeCount!),
                  const SizedBox(width: RifloSpacingX.x6),
                ],
                if (widget.trailingDot != null)
                  Container(
                    width: RifloSpacingX.sidebarHostDot,
                    height: RifloSpacingX.sidebarHostDot,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.trailingDot,
                      boxShadow:
                          widget.trailingDot == RifloColors.online ||
                              widget.trailingDot == RifloColors.warning
                          ? [
                              BoxShadow(
                                color: widget.trailingDot!.withValues(
                                  alpha: 0.7,
                                ),
                                blurRadius: 4,
                              ),
                            ]
                          : null,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

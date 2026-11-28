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

  @override
  Widget build(BuildContext context) {
    if (_sessionDevice != null) {
      return RemoteSessionPage(
        key: ValueKey(_sessionDevice!.id),
        device: _sessionDevice!,
        onClose: () => setState(() => _sessionDevice = null),
      );
    }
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
        ],
      ),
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
          decoration: BoxDecoration(
            color: RifloColors.sidebarBase,
            border: const Border(
              right: BorderSide(color: RifloColorsX.hairline),
            ),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                RifloColors.accent.withValues(
                  alpha: RifloOpacityX.sidebarTopGlow,
                ),
                Colors.transparent,
              ],
              stops: const [0, 0.28],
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
                          SizedBox(height: 2),
                        ],
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 46),
                    child: Text(
                      sharing ? S.thisMacShared : S.remoteDesktop,
                      style: RifloTypography.caption2,
                    ),
                  ),
                  const SizedBox(height: 26),
                  SidebarItem(
                    index: 0,
                    selected: selected,
                    icon: Icons.devices_other,
                    selectedIcon: Icons.devices_other,
                    title: S.navDevices,
                    onSelected: onSelected,
                  ),
                  const SizedBox(height: RifloSpacing.sidebarSectionSpacing),
                  SidebarItem(
                    index: 1,
                    selected: selected,
                    icon: Icons.desktop_mac,
                    selectedIcon: Icons.desktop_mac,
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
    return MouseRegion(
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
                isSelected ? (widget.selectedIcon ?? widget.icon) : widget.icon,
                size: 15,
                color: isSelected ? RifloColors.accent : color,
              ),
              const SizedBox(width: RifloSpacing.sidebarItemSpacing),
              Expanded(
                child: Text(
                  widget.title,
                  style: RifloTypography.callout.copyWith(
                    color: color,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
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
                    boxShadow: widget.trailingDot == RifloColors.online
                        ? [
                            BoxShadow(
                              color: RifloColors.online.withValues(alpha: 0.7),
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
    );
  }
}

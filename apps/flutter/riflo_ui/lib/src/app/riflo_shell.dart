import 'package:material_ui/material_ui.dart';

import '../data/device_directory.dart';
import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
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
                    title: S.navDevices,
                    onSelected: onSelected,
                  ),
                  const SizedBox(height: RifloSpacing.sidebarSectionSpacing),
                  SidebarItem(
                    index: 1,
                    selected: selected,
                    icon: Icons.desktop_mac,
                    title: S.navThisMac,
                    onSelected: onSelected,
                  ),
                  const SizedBox(height: RifloSpacing.sidebarSectionSpacing),
                  SidebarItem(
                    index: 2,
                    selected: selected,
                    icon: Icons.settings_outlined,
                    title: S.navSettings,
                    onSelected: onSelected,
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      StatusDot(
                        size: RifloSpacingX.sidebarHostDot,
                        pulsing: sharing,
                        color: sharing
                            ? RifloColors.online
                            : RifloColors.statusOffDim,
                      ),
                      const SizedBox(width: RifloSpacingX.x8),
                      Expanded(
                        child: Text(
                          active > 0
                              ? S.devicesConnected(active)
                              : sharing
                              ? S.online
                              : S.offline,
                          style: RifloTypography.caption2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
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
  });
  final int index;
  final int selected;
  final IconData icon;
  final String title;
  final ValueChanged<int> onSelected;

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
            shape: RifloRadius.shape(RifloRadius.control),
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
                widget.icon,
                size: 17,
                color: isSelected ? RifloColors.accent : color,
              ),
              const SizedBox(width: RifloSpacing.sidebarItemSpacing),
              Expanded(
                child: Text(
                  widget.title,
                  style: RifloTypography.body.copyWith(
                    color: color,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

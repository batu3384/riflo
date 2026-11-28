import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/device_directory.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.directory});
  final RifloDirectory directory;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _clipboard = true;
  bool _lanOnly = false;
  String _language = 'system';

  Future<void> _copyIdentity() async {
    await Clipboard.setData(
      ClipboardData(text: widget.directory.localInfo.peerId),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(S.copied), duration: Duration(seconds: 1)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.directory,
      builder: (context, _) {
        final compact = MediaQuery.sizeOf(context).width < 720;
        final local = widget.directory.localInfo;
        final paired = widget.directory.devices
            .where((d) => d.isPaired)
            .toList();
        return SingleChildScrollView(
          padding: EdgeInsets.all(compact ? 18 : RifloSpacing.thisMacPadding),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: RifloSpacing.thisMacMaxWidth,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    S.settings,
                    style: compact
                        ? RifloTypographyX.pageTitleCompact
                        : RifloTypography.pageTitle,
                  ),
                  const SizedBox(height: RifloSpacing.thisMacSectionSpacing),
                  SettingsCard(
                    title: S.language,
                    icon: Icons.translate,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            S.appLanguage,
                            style: RifloTypography.body,
                          ),
                        ),
                        DropdownButton<String>(
                          value: _language,
                          dropdownColor: const Color(0xFF181D26),
                          underline: const SizedBox.shrink(),
                          items: const [
                            DropdownMenuItem(
                              value: 'system',
                              child: Text('System'),
                            ),
                            DropdownMenuItem(
                              value: 'en',
                              child: Text('English'),
                            ),
                            DropdownMenuItem(
                              value: 'tr',
                              child: Text('Türkçe'),
                            ),
                          ],
                          onChanged: (value) =>
                              setState(() => _language = value ?? 'system'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.session,
                    icon: Icons.desktop_windows_outlined,
                    child: _toggleRow(
                      S.shareClipboard,
                      S.shareClipboardDetail,
                      _clipboard,
                      (v) => setState(() => _clipboard = v),
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.network,
                    icon: Icons.wifi,
                    child: _toggleRow(
                      S.lanOnly,
                      S.lanOnlyDetail,
                      _lanOnly,
                      (v) => setState(() => _lanOnly = v),
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.thisDevice,
                    icon: Icons.desktop_mac_outlined,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          S.identitySecurityDetail,
                          style: RifloTypography.callout.copyWith(
                            color: RifloColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: RifloSpacingX.x12),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: SelectableText(
                                local.peerId.isEmpty
                                    ? S.noIdentityYet
                                    : local.peerId,
                                style: RifloTypography.mono.copyWith(
                                  fontSize: 11,
                                  color: RifloColors.textPrimary,
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: local.peerId.isEmpty
                                  ? null
                                  : _copyIdentity,
                              icon: const Icon(Icons.copy_rounded, size: 18),
                              color: RifloColors.textSecondary,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.pairedDevices,
                    icon: Icons.link,
                    detail: paired.isEmpty
                        ? S.noPairedDevices
                        : S.forgetClosesSession,
                    child: paired.isEmpty
                        ? Text(
                            S.pairedDevicesHint,
                            style: RifloTypography.callout.copyWith(
                              color: RifloColors.textSecondary,
                            ),
                          )
                        : Column(
                            children: [
                              for (final device in paired)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Row(
                                    children: [
                                      Icon(
                                        device.icon,
                                        color: RifloColors.accent,
                                        size: 20,
                                      ),
                                      const SizedBox(width: RifloSpacingX.x12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              device.displayName,
                                              style: RifloTypography.body,
                                            ),
                                            Text(
                                              device.statusText,
                                              style: RifloTypography.caption
                                                  .copyWith(
                                                    color: RifloColors
                                                        .textSecondary,
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: () =>
                                            widget.directory.forget(device),
                                        child: const Text(
                                          S.forget,
                                          style: TextStyle(
                                            color: RifloColors.danger,
                                          ),
                                        ),
                                      ),
                                    ],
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
  }

  Widget _toggleRow(
    String title,
    String detail,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: RifloTypography.body),
              const SizedBox(height: RifloSpacingX.x4),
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
    );
  }
}

class SettingsCard extends StatelessWidget {
  const SettingsCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.detail,
  });
  final String title;
  final IconData icon;
  final Widget child;
  final String? detail;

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
          Row(
            children: [
              Icon(icon, color: RifloColors.accent, size: 17),
              const SizedBox(width: RifloSpacingX.x8),
              Text(title, style: RifloTypography.sectionHeader),
            ],
          ),
          if (detail != null) ...[
            const SizedBox(height: RifloSpacingX.x6),
            Text(
              detail!,
              style: RifloTypography.caption.copyWith(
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

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/device_directory.dart';
import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'riflo_l10n.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.directory});
  final RifloDirectory directory;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _copied = false;

  void _updateHostSetting(
    Future<void> Function(bool enabled) update,
    bool enabled,
  ) {
    unawaited(
      update(enabled).catchError((Object _) async {
        // Basarisiz yazimda gercek kalici degeri geri yukle — toggle kullaniciya
        // uygulanmamis bir state'i gostermez.
        await widget.directory.refreshHostSettings();
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(S.settingsSaveFailed)));
        }
      }),
    );
  }

  Future<void> _copyIdentity() async {
    await Clipboard.setData(
      ClipboardData(text: widget.directory.localInfo.peerId),
    );
    if (!mounted) return;
    setState(() => _copied = true);
    // macOS parity: buton etiketi 1.6sn "Kopyalandı" kalir, sonra geri doner.
    Future<void>.delayed(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  /// Yikici aksiyon — eslesme kaydi silinir ve varsa aktif oturum kapanir;
  /// onay dialogu olmadan dogrudan forget cagrilmasi audit'te kritik
  /// bulguydu. Mesaj library varyantindan farkli: oturum kapanisi da soylenir.
  Future<void> _confirmForget(RifloDevice device) async {
    final yes = await showRifloConfirmDialog(
      context,
      title: S.forgetDeviceTitle,
      message: S.forgetDeviceMessageSession(device.displayName),
      confirmLabel: S.forget,
    );
    if (yes == true) await widget.directory.forget(device);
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
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            S.appLanguage,
                            style: RifloTypography.body,
                          ),
                        ),
                        // macOS `.menu` picker parity — secim hemen uygulanir
                        // ve ui-settings.json'a yazilir; kok AnimatedBuilder
                        // tum agaci yeni dilde yeniden kurar.
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: ShapeDecoration(
                            shape: RifloRadius.shape(RifloRadius.control),
                            color: RifloColors.inputFill,
                          ),
                          child: DropdownButton<String>(
                            value: RifloL10n.instance.preference,
                            dropdownColor: RifloColorsX.menuSurface,
                            underline: const SizedBox.shrink(),
                            isDense: true,
                            borderRadius: BorderRadius.circular(
                              RifloRadius.control,
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 'system',
                                child: Text(S.system),
                              ),
                              const DropdownMenuItem(
                                value: 'tr',
                                child: Text('Türkçe'),
                              ),
                              const DropdownMenuItem(
                                value: 'en',
                                child: Text('English'),
                              ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                RifloL10n.instance.setPreference(value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.session,
                    child: _toggleRow(
                      S.shareClipboard,
                      S.shareClipboardDetail,
                      widget.directory.hostSettings.clipboardSync,
                      (v) => _updateHostSetting(
                        widget.directory.setClipboardSync,
                        v,
                      ),
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.network,
                    child: _toggleRow(
                      S.lanOnly,
                      S.lanOnlyDetail,
                      widget.directory.hostSettings.lanOnly,
                      (v) => _updateHostSetting(widget.directory.setLanOnly, v),
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.thisDevice,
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
                            // macOS SettingsView parity: ikon degil cam
                            // etiketli buton — kopyalama sonrasi "Kopyalandı".
                            RifloButton(
                              label: _copied ? S.copied : S.copyIdentity,
                              onPressed: local.peerId.isEmpty
                                  ? null
                                  : _copyIdentity,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: RifloSpacingX.settingsSectionSpacing),
                  SettingsCard(
                    title: S.pairedDevices,
                    detail:
                        '${S.pairedDevicesControlDetail} · '
                        '${paired.isEmpty ? S.noPairedDevices : S.forgetClosesSession}',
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
                                            _confirmForget(device),
                                        child: Text(
                                          S.forget,
                                          style: const TextStyle(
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
    required this.child,
    this.detail,
  });
  final String title;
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
          Text(title, style: RifloTypography.sectionHeader),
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

import 'package:material_ui/material_ui.dart';

import 'riflo_theme.dart';

/// Gelistirici onizleme ekrani — Faz 2 theme token'larinin gorsel dogrulamasi.
/// Spike akisini etkilemez; main.dart AppBar'indan acilir. Production'da
/// kaldirilabilir veya debug-only bir route arkasina tasinabilir.
class ThemeShowcase extends StatelessWidget {
  const ThemeShowcase({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          const AmbientMeshBackground(),
          ListView(
            padding: const EdgeInsets.symmetric(
              horizontal: RifloSpacing.libraryPaddingH,
              vertical: RifloSpacing.libraryPaddingTop,
            ),
            children: [
              Text('Tema önizleme', style: RifloTypography.pageTitle),
              const SizedBox(height: 6),
              Text('macOS SwiftUI token portu — Faz 2 dilim 1',
                  style: RifloTypography.callout.copyWith(color: RifloColors.textSecondary)),
              const SizedBox(height: RifloSpacing.librarySectionSpacing),

              // ---- Renk paleti ----
              Text('Renkler', style: RifloTypography.sectionHeader),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: const [
                  _Swatch(color: RifloColors.accent, name: 'accent', hex: '0xFF2EA8FF'),
                  _Swatch(color: RifloColors.cyan, name: 'cyan', hex: '0xFF40DBF2'),
                  _Swatch(color: RifloColors.online, name: 'online', hex: '0xFF3DDB85'),
                  _Swatch(color: RifloColors.warning, name: 'warning', hex: '0xFFFFB240'),
                  _Swatch(color: RifloColors.danger, name: 'danger', hex: '0xFFFF5C5C'),
                  _Swatch(color: RifloColors.sidebarBase, name: 'sidebarBase', hex: '0xFF12171F'),
                ],
              ),
              const SizedBox(height: RifloSpacing.librarySectionSpacing),

              // ---- Cam yuzeyler ----
              Text('Cam yüzeyler', style: RifloTypography.sectionHeader),
              const SizedBox(height: 12),
              Row(
                children: [
                  const GlassChip(text: 'Çevrimiçi', icon: Icons.circle, iconSize: 7, tint: RifloColors.online),
                  const SizedBox(width: 10),
                  const GlassChip(text: 'Etkin', icon: Icons.play_arrow, tint: RifloColors.accent),
                  const SizedBox(width: 10),
                  const GlassChip(text: 'Tint yok'),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: RifloSpacing.gridMinCardWidth,
                child: GlassCard(
                  padding: const EdgeInsets.all(RifloSpacing.deviceCardPadding),
                  shadows: RifloGlass.cardShadow,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          GlassCircle(
                            size: 32,
                            child: Icon(Icons.desktop_mac, size: 13, color: RifloColors.textBright),
                          ),
                          const Spacer(),
                          const GlassChip(text: 'Çevrimiçi', icon: Icons.circle, iconSize: 7, tint: RifloColors.online),
                        ],
                      ),
                      // ---- Tipografi ----
              Text('Tipografi (Inter — macOS ramp)', style: RifloTypography.sectionHeader),
              const SizedBox(height: 12),
              GlassCard(
                padding: const EdgeInsets.all(RifloSpacing.settingsCardPadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('pageTitle 40 bold — Cihazlarınız', style: RifloTypography.pageTitle.copyWith(fontSize: 28)),
                    const SizedBox(height: 10),
                    Text('sheetTitle 17 bold', style: RifloTypography.sheetTitle),
                    Text('sectionHeader 15 bold', style: RifloTypography.sectionHeader),
                    Text('headline 13 bold', style: RifloTypography.headline),
                    Text('body 13 regular — Cihazlar aranıyor, eşleşmek için dokunun.',
                        style: RifloTypography.body),
                    Text('callout 12 regular', style: RifloTypography.callout),
                    Text('subheadline 11 — ikincil metin', style: RifloTypography.subheadline),
                    Text('caption 10 — meta satırı', style: RifloTypography.caption),
                    Text('012345 monospacedDigit', style: RifloTypography.statsMono),
                  ],
                ),
              ),
              const SizedBox(height: RifloSpacing.librarySectionSpacing),

              const SizedBox(height: 40),
                      Text('Batu’nun Mac’i', style: RifloTypography.cardTitle),
                      const SizedBox(height: 3),
                      Text('Hazır · Yerel ağ',
                          style: RifloTypography.caption.copyWith(color: RifloColors.cardSubtitle)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              GlassCard(
                radius: RifloRadius.hero,
                tint: RifloColors.accent,
                tintOpacity: RifloGlass.tintSharingPrompt,
                padding: const EdgeInsets.all(RifloSpacing.heroPadding),
                child: Row(
                  children: [
                    GlassCircle(
                      size: 52,
                      child: Icon(Icons.smartphone, size: 20, color: RifloColors.accent),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Tint’li cam — SharingPrompt örneği', style: RifloTypography.headline),
                          const SizedBox(height: 3),
                          Text('accent tint 0.18 + blur sigma ${RifloGlass.blurSigma}',
                              style: RifloTypography.callout.copyWith(color: RifloColors.textSecondary)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 40),
            ],
          ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.name, required this.hex});

  final Color color;
  final String name;
  final String hex;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      radius: RifloRadius.control,
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 52,
            height: 32,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: RifloColors.glassBorder),
            ),
          ),
          const SizedBox(height: 8),
          Text(name, style: RifloTypography.captionSemibold),
          Text(hex, style: RifloTypography.caption2),
        ],
      ),
    );
  }
}

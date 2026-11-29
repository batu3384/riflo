import 'package:material_ui/material_ui.dart';

import 'riflo_colors.dart';

export 'riflo_colors.dart';
export 'mesh_gradient.dart';
export 'glass_card.dart';

/// Riflo design token'lari — macOS SwiftUI arayuzunun birebir portu.
///
/// Kaynak dosyalar:
/// - `RifloKit/Sources/RifloKit/UI/Theme.swift` (renkler, mesh, chip, brandmark)
/// - `RifloKit/Sources/RifloKit/UI/LibraryView.swift` (kutuphane grid, kart, filtre)
/// - `RifloKit/Sources/RifloKit/UI/SessionChrome.swift` (oturum kartlari, sohbet)
/// - `RifloKit/Sources/RifloKit/UI/SettingsView.swift` (ayar kartlari)
/// - `RifloMac/Sources/RifloMac/MainWindow.swift` (sidebar)
/// - `RifloMac/Sources/RifloMac/ThisMacView.swift` (hero, izin kartlari)
///
/// SSOT prensibi: hicbir component literal deger kullanmaz; tum degerler burada
/// named constant. SwiftUI tarafinda verilen acik numerik degerler (padding,
/// radius, pt) birebir tasindi. Platform varsayilanina bagli degerlerde
/// (semantic font boyutlari, label renkleri) macOS canonical olcumleri kullanildi;
/// bu durumlar yorumlarda isaretli.

// ---------------------------------------------------------------------------
// Radius — SwiftUI `style: .continuous` tum koselerde; Flutter karsiligi
// ContinuousRectangleBorder (squircle). Yardimci: RifloRadius.shape().
// ---------------------------------------------------------------------------

abstract final class RifloRadius {
  /// Cihaz karti + ayar karti — Theme.swift `Riflo.cardRadius = 22`.
  static const double card = 22;

  /// Uzaktan baglan giris satiri — LibraryView `cornerRadius: 20`.
  static const double remoteEntry = 20;

  /// Oturum durum karti (baglaniyor/hata) — SessionChrome `cornerRadius: 24`.
  static const double statusCard = 24;

  /// "Bu Mac" hero karti — ThisMacView `cornerRadius: 24`.
  static const double hero = 24;

  /// Transfer toast, adim karti, sohbet balonu — `cornerRadius: 18`.
  static const double toast = 18;
  static const double stepCard = 18;
  static const double chatBubble = 18;

  /// Aktif oturum uyarisi bandi — ThisMacView `cornerRadius: 16`.
  static const double banner = 16;

  /// QR kod kutusu — ThisMacView `cornerRadius: 14`.
  static const double qrBox = 14;

  /// Sidebar butonu, PIN hanesi, drop-target cercevesi — `cornerRadius: 12`.
  static const double control = 12;

  /// Continuous-corner shape uretici — SwiftUI `RoundedRectangle(style: .continuous)`.
  static ContinuousRectangleBorder shape(double radius) =>
      ContinuousRectangleBorder(borderRadius: BorderRadius.circular(radius));

  /// Kapsul — SwiftUI `.capsule` / `Capsule()`.
  static const StadiumBorder capsule = StadiumBorder();
}

// ---------------------------------------------------------------------------
// Spacing — SwiftUI padding/spacing literal'leri birebir.
// ---------------------------------------------------------------------------

abstract final class RifloSpacing {
  // Kutuphane sayfa duzeni (LibraryView body padding)
  static const double libraryPaddingH = 34; // macOS: .padding(.horizontal, 34)
  static const double libraryPaddingHCompact = 18;
  static const double libraryPaddingTop = 26;
  static const double libraryPaddingTopCompact = 8;
  static const double libraryPaddingBottom = 40;
  static const double libraryMaxWidth = 1400;
  static const double librarySectionSpacing = 26; // VStack(spacing: 26)

  // Cihaz grid'i (LibraryView columns)
  static const double gridSpacing = 22;
  static const double gridSpacingCompact = 16;
  static const double gridMinCardWidth = 270;
  static const double gridMaxCardWidth = 380;

  // Kartlar
  static const double deviceCardPadding = 14; // DeviceCard face .padding(14)
  static const double settingsCardPadding = 20; // SettingsView card .padding(20)
  static const double heroPadding = 22; // ThisMacView hero .padding(22)
  static const double statusCardPadding = 26; // SessionChrome card .padding(26)
  static const double sheetPadding = 26; // TypeTextSheet/ConnectById .padding(26)
  static const double pairingSheetPadding = 28; // PairingSheet .padding(28)
  static const double bannerPadding = 16; // activeBanner .padding(16)
  static const double sharingPromptPadding = 18; // SharingPrompt .padding(18)
  static const double remoteEntryPadding = 12; // remoteEntry .padding(12)

  // Chip / filtre kapsulleri
  static const double chipPaddingH = 10; // GlassChip .padding(.horizontal, 10)
  static const double chipPaddingV = 5;
  static const double chipSpacing = 5; // GlassChip HStack(spacing: 5)
  static const double filterChipPaddingH = 11;
  static const double filterChipPaddingV = 6;
  static const double filterBarSpacing = 6; // GlassEffectContainer(spacing: 6)

  // Sidebar (MainWindow)
  static const double sidebarWidthMin = 200;
  static const double sidebarWidthIdeal = 228;
  static const double sidebarWidthMax = 268;
  static const double sidebarPaddingH = 10;
  static const double sidebarItemPaddingH = 10;
  static const double sidebarItemMinHeight = 44;
  static const double sidebarItemSpacing = 10;
  static const double sidebarSectionSpacing = 4;

  // Oturum toolbar'i (SessionView+macOS toolbar)
  static const double toolbarPaddingH = 16;
  static const double toolbarPaddingV = 9;
  static const double toolbarSpacing = 14;
  static const double toolbarTopOffset = 10;

  // "Bu Mac" sayfasi
  static const double thisMacPadding = 28;
  static const double thisMacMaxWidth = 760;
  static const double thisMacSectionSpacing = 22;

  // Sohbet (SessionChrome ChatPanel)
  static const double chatPadding = 14; // LazyVStack .padding(14)
  static const double chatBubblePaddingH = 14;
  static const double chatBubblePaddingV = 10;
  static const double chatInputBarPadding = 12;
  static const double chatInputPaddingH = 14;
  static const double chatInputPaddingV = 10;

  // Dokunma hedefi (Apple HIG 44pt — codebase'de frame(width: 44, height: 44) ve minHeight: 44)
  static const double hitTarget = 44;
}

// ---------------------------------------------------------------------------
// Hareket — SwiftUI animation parametreleri.
// ---------------------------------------------------------------------------

abstract final class RifloMotion {
  /// PressableStyle basin-c birak yayi — `.spring(duration: 0.22, bounce: 0.3)`.
  static final SpringDescription pressSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 220),
    bounce: 0.3,
  );

  /// Kart hover yayi — `.spring(duration: 0.28, bounce: 0.25)`.
  static final SpringDescription hoverSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 280),
    bounce: 0.25,
  );

  /// Sidebar secim kapsulu — `.spring(duration: 0.34, bounce: 0.16)`.
  static final SpringDescription sidebarSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 340),
    bounce: 0.16,
  );

  /// Genel snappy — `.snappy(duration: 0.22)` (chrome gorunumu, toast, sohbet scroll).
  static const Duration snappy = Duration(milliseconds: 220);

  /// Kalite anahtari — `.snappy(duration: 0.18)`.
  static const Duration snappyFast = Duration(milliseconds: 180);

  /// Video belirme — `.smooth(duration: 0.28)`.
  static const Duration smooth = Duration(milliseconds: 280);

  /// StatusDot nefes alma — `.easeOut(duration: 1.8)` repeat.
  static const Duration statusPulse = Duration(milliseconds: 1800);

  /// Oturum toolbar'i hareketsizlikte gizlenme suresi — `Task.sleep(seconds: 4)`.
  static const Duration chromeHideDelay = Duration(seconds: 4);

  /// Bos-kutuphane radari minimum gorunum suresi. mDNS LAN'da ilk cihazi
  /// 100-300ms icinde dusurdugu icin kapi olmadan radar flash'lanir; bos durum
  /// en az bu kadar tutulur, icerik cikisi crossfade ile olur.
  static const Duration emptyStateMinVisible = Duration(milliseconds: 1800);

  /// Kutuphane header'i tarama mikro-gostergesinin ilk-tarama penceresi.
  /// Discovery hic durmadigi icin "tarama aktif" kalici bir sinyal degildir;
  /// gosterge yalniz sayfa acilisindaki ilk mDNS patlamasinin konservatif
  /// ust sinirini temsil eder.
  static const Duration scanWindow = Duration(seconds: 4);

  // Mesh arka plan drift parametreleri (Theme.swift mesh(at:)):
  // drift  = sin(t / 9)  * 0.08   — yatay/dikey kontrol noktasi kaymasi
  // drift2 = cos(t / 11) * 0.08
  // glow   = (sin(t / 13) + 1) / 2 — parlaklik solunumu (0..1)
  static const double meshDriftAmplitude = 0.08;
  static const double meshDriftPeriodA = 9; // sin(t/9)
  static const double meshDriftPeriodB = 11; // cos(t/11)
  static const double meshGlowPeriod = 13; // sin(t/13)
}

// ---------------------------------------------------------------------------
// Glass / elevation parametreleri.
// SwiftUI `.glassEffect` numerik parametre expose etmez; blur/saturate degerleri
// winapp webui'nin parity kabul gormus CSS degerlerinden (index.html):
// .glass → blur(24px) saturate(1.3); .sidebar → blur(40px) saturate(1.4).
// CSS blur() parametresi Gaussian standart sapmasidir — Flutter sigma ile ayni.
// ---------------------------------------------------------------------------

abstract final class RifloGlass {
  /// Standart cam yuzey blur'u.
  static const double blurSigma = 24;

  /// Sidebar gibi genis cam yuzeyler.
  static const double blurSigmaStrong = 40;

  /// Standart doygunluk carpani (saturate(1.3)).
  static const double saturation = 1.3;

  /// Guclu yuzey doygunluk carpani (saturate(1.4)).
  static const double saturationStrong = 1.4;

  /// Kart golgesi — LibraryView `.shadow(color: .black.opacity(0.35), radius: 12, y: 6)`.
  static const List<BoxShadow> cardShadow = [
    BoxShadow(color: RifloColors.cardShadow, blurRadius: 12, offset: Offset(0, 6)),
  ];

  /// Kart hover golgesi — `Riflo.accent.opacity(0.35), radius: 24, y: 10`.
  static final List<BoxShadow> cardShadowHover = [
    BoxShadow(
      color: RifloColors.accent.withValues(alpha: 0.35),
      blurRadius: 24,
      offset: const Offset(0, 10),
    ),
  ];

  /// BrandMark golgesi — `Riflo.accent.opacity(0.35), radius: size * 0.25`.
  static List<BoxShadow> brandMarkShadow(double size) => [
        BoxShadow(
          color: RifloColors.accent.withValues(alpha: 0.35),
          blurRadius: size * 0.25,
        ),
      ];

  /// Tint'li cam varyantlari — SwiftUI `.regular.tint(color.opacity(x))`
  /// cagri­larinin opacity degerleri:
  static const double tintChip = 0.35; // GlassChip tint
  static const double tintFilterActive = 0.55; // filtre secili kapsul accent
  static const double tintPlayButton = 0.75; // kart oynat butonu accent
  static const double tintSharingPrompt = 0.18; // SharingPrompt accent
  static const double tintActiveBanner = 0.22; // aktif oturum banner warning
  static const double tintDropTarget = 0.6; // drop-target accent
}

// ---------------------------------------------------------------------------
// Tipografi — macOS system text style ramp'i.
//
// Apple tarafi SF Pro / SF Pro Rounded kullanir; lisans kisiti yuzunden Windows'ta
// dagitilamaz. Cross-platform standart esdeger Inter — winapp webui de ayni secimi
// yapmisti (assets birebir kopya). macOS point boyutlari AppKit
// preferredFont(forTextStyle:) ile dogrulandi:
//   largeTitle 26, title 22, title2 17, title3 15, headline 13 bold, body 13,
//   callout 12, subheadline 11, footnote/caption/caption2 10.
// `.rounded` design varyanti Inter'da yok — basliklar ayni agirlik/boyutta Inter
/// ile cizilir (bilinen sapma; rounded font karari kullanicida).
// ---------------------------------------------------------------------------

abstract final class RifloTypography {
  static const String fontFamily = 'Inter';

  static const TextStyle _base = TextStyle(
    fontFamily: fontFamily,
    color: RifloColors.textPrimary,
    fontWeight: FontWeight.w400,
  );

  /// `.system(size: 40, weight: .bold, design: .rounded)` — sayfa basliklari
  /// ("Cihazlariniz", "Bu Mac", "Ayarlar").
  static final TextStyle pageTitle = _base.copyWith(
    fontSize: 40,
    fontWeight: FontWeight.w700,
    color: RifloColors.textBright,
  );

  /// `.title2` rounded bold — sheet/panel basliklari (17 bold).
  static final TextStyle sheetTitle = _base.copyWith(
    fontSize: 17,
    fontWeight: FontWeight.w700,
    color: RifloColors.textBright,
  );

  /// `.title3` rounded bold — SectionHeader (15 bold).
  static final TextStyle sectionHeader = _base.copyWith(
    fontSize: 15,
    fontWeight: FontWeight.w700,
    color: RifloColors.textBright,
  );

  /// `.headline` — kart adi, panel basligi (macOS: 13 bold).
  static final TextStyle headline = _base.copyWith(
    fontSize: 13,
    fontWeight: FontWeight.w700,
    color: RifloColors.textBright,
  );

  /// `.headline` varyanti — cihaz karti adi compact olmayan duzende
  /// headline rounded bold; boyut ayni.
  static final TextStyle cardTitle = headline;

  /// `.body` — 13 regular.
  static final TextStyle body = _base.copyWith(fontSize: 13);

  /// `.callout` — 12 regular. Sik kullanilan semibold varyanti asagida.
  static final TextStyle callout = _base.copyWith(fontSize: 12);
  static final TextStyle calloutSemibold = _base.copyWith(
    fontSize: 12,
    fontWeight: FontWeight.w600,
  );
  static final TextStyle calloutMedium = _base.copyWith(
    fontSize: 12,
    fontWeight: FontWeight.w500,
  );

  /// `.subheadline` — 11 regular (SectionHeader detail).
  static final TextStyle subheadline = _base.copyWith(
    fontSize: 11,
    color: RifloColors.textSecondary,
  );

  /// `.caption` — 10 regular (meta satirlar).
  static final TextStyle caption = _base.copyWith(fontSize: 10);
  static final TextStyle captionSemibold = _base.copyWith(
    fontSize: 10,
    fontWeight: FontWeight.w600,
    color: RifloColors.textBright,
  );

  /// `.caption2` — 10 regular, ikincil (sidebar alt baslik, kalite ipucu).
  /// macOS'ta caption ile ayni boyut; gorsel ayrim renkten gelir.
  static final TextStyle caption2 = _base.copyWith(
    fontSize: 10,
    color: RifloColors.textSecondary,
  );

  /// Rozet (ChatBadge) — `.system(size: 10, weight: .bold)`.
  static final TextStyle badge = _base.copyWith(
    fontSize: 10,
    fontWeight: FontWeight.w700,
    color: RifloColors.textBright,
  );

  /// PIN hanesi — `.system(size: 26, weight: .semibold, design: .rounded)` monospacedDigit.
  static final TextStyle pinDigit = _base.copyWith(
    fontSize: 26,
    fontWeight: FontWeight.w600,
    color: RifloColors.textBright,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  /// Eşleştirme kodu — `.system(size: 40, weight: .semibold, design: .rounded)` monospacedDigit.
  static final TextStyle pairingCode = _base.copyWith(
    fontSize: 40,
    fontWeight: FontWeight.w600,
    color: RifloColors.textBright,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  /// Canli istatistik — `.caption.monospacedDigit()`.
  static final TextStyle statsMono = _base.copyWith(
    fontSize: 10,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  /// Monospace govde — baglanti detay paneli `.system(.body, design: .monospaced)`.
  /// Inter'in monospace varyanti yok; platform monospace fallback'i.
  static const TextStyle mono = TextStyle(
    fontFamily: 'monospace',
    fontSize: 13,
    color: RifloColors.textPrimary,
  );

  /// Sidebar oge etiketi — `.callout.weight(.medium/.semibold)`.
  static final TextStyle sidebarItem = _base.copyWith(
    fontSize: 12,
    fontWeight: FontWeight.w500,
    color: RifloColors.sidebarIdleText,
  );
  static final TextStyle sidebarItemActive = _base.copyWith(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    color: RifloColors.textBright,
  );
}

// ---------------------------------------------------------------------------
// ThemeData — Material tarafina kopru. Bilesenler dogrudan token'lari kullanir;
// bu ThemeData scaffold/dialog/temel widget'larin zeminini kurar.
// ---------------------------------------------------------------------------

ThemeData buildRifloTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: RifloColors.sessionBlack,
    splashFactory: NoSplash.splashFactory,
    textTheme: base.textTheme
        .apply(
          fontFamily: RifloTypography.fontFamily,
          bodyColor: RifloColors.textPrimary,
          displayColor: RifloColors.textBright,
        ),
    colorScheme: const ColorScheme.dark(
      primary: RifloColors.accent,
      secondary: RifloColors.cyan,
      error: RifloColors.danger,
      surface: RifloColors.sidebarBase,
      onSurface: RifloColors.textPrimary,
    ),
    dividerColor: RifloColors.inputFill,
  );
}

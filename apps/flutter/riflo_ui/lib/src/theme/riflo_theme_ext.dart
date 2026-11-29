import 'package:material_ui/material_ui.dart';

import 'riflo_theme.dart';

/// Faz 2 dilim 2 component token'lari — SwiftUI kaynaklarinda acik verilen ama
/// dilim 1 cekirdek token setine girmeyen olcu/alpha degerleri.
/// Kaynaklar: LibraryView.swift, PairingSheet.swift, MainWindow.swift,
/// ThisMacView.swift, SettingsView.swift.
abstract final class RifloSpacingX {
  static const double x2 = 2;
  static const double x3 = 3;
  static const double x4 = 4;
  static const double x6 = 6;
  static const double x7 = 7;
  static const double x8 = 8;
  static const double x10 = 10;
  static const double x12 = 12;
  static const double x14 = 14;
  static const double x16 = 16;
  static const double x18 = 18;
  static const double x20 = 20;
  static const double x22 = 22;
  static const double x26 = 26;
  static const double x28 = 28;
  static const double x36 = 36;
  static const double x40 = 40;
  static const double x42 = 42;
  static const double x52 = 52;
  static const double x64 = 64;

  // Library / cards
  static const double previewAspect = 16 / 10;
  static const double deviceTitleSpacing = 3;
  static const double deviceMenuTrailing = 70;
  static const double deviceMenuBottom = 14;
  static const double deviceIconCircle = 32;
  static const double nearbyIconCircle = 42;
  static const double nearbyPaddingLeading = 8;
  static const double nearbyPaddingTrailing = 10;
  static const double nearbyPaddingV = 8;
  static const double nearbyPairPaddingH = 14;
  static const double nearbyPairPaddingV = 7;
  static const double emptyRadarUnit = 55;
  static const double emptyRadarBase = 90;
  static const double emptyRadarDiameter = 140;
  static const double emptyRadarHeight = 210;
  static const double emptyIconCircle = 78;
  static const double emptyStepMinWidth = 150;
  static const double emptyStepMinHeight = 88;
  static const double filterEmptyMinHeight = 160;

  // Sheets
  static const double pairingSheetWidth = 420;
  static const double connectSheetWidth = 480;
  static const double pinBoxWidth = 44;
  static const double pinBoxHeight = 54;
  static const double pinBoxSpacing = 10;
  static const double sheetIconTopPadding = 8;
  static const double sheetIconSize = 38;

  // Settings / This device
  static const double settingsSectionSpacing = 18;
  static const double settingsContentSpacing = 14;
  static const double settingsTitleSpacing = 4;
  static const double settingsIconWidth = 28;
  static const double qrImageSize = 150;
  static const double qrPadding = 10;
  static const double pairingCodeSpacing = 26;
  static const double heroIconWidth = 64;
  static const double hostStatusDot = 8;
  static const double sidebarHostDot = 7;

  // Shared controls
  static const double buttonPaddingH = 14;
  static const double buttonPaddingV = 8;
  static const double buttonMinHeight = 36;
  static const double dialogMaxWidth = 420;
}

abstract final class RifloOpacityX {
  static const double sidebarSelectionFill = 0.22;
  static const double sidebarSelectionEdgeA = 0.85;
  static const double sidebarSelectionEdgeB = 0.28;
  static const double sidebarTopGlow = 0.16;
  static const double hairline = 0.08;
  static const double pinInactiveBorder = 0.10;
  static const double heroFillWhite = 0.03;
  static const double heroAccentRunning = 0.22;
  static const double heroAccentStopped = 0.06;
  static const double previewIconBottomWhite = 0.72;
  static const double previewShadow = 0.55;
  static const double previewOfflineBrightness = 0.08;
  static const double invisibleTextField = 0.02;
}

abstract final class RifloColorsX {
  static const Color transparent = Color(0x00000000);
  static const Color previewTop = Color(0xFF212121); // white 0.13
  static const Color previewBottom = Color(0xFF0D0D0D); // white 0.05
  static const Color previewIconBottom = Color(0xB8FFFFFF); // white 0.72
  static const Color previewShadow = Color(0x8C000000); // black 0.55
  static const Color hairline = Color(0x14FFFFFF); // white 0.08
  static const Color menuSurface = Color(0xFF181D26);
  static const Color qrBackground = Color(0xFFFFFFFF);
  static const Color qrForeground = Color(0xFF000000);
}

abstract final class RifloTypographyX {
  /// SwiftUI `.title2.weight(.semibold)` — macOS title2 17pt.
  static final TextStyle title2Semibold = RifloTypography.sheetTitle.copyWith(
    fontWeight: FontWeight.w600,
  );

  /// SwiftUI `.title2` rounded bold — bos kutuphane/sheet varyanti.
  static final TextStyle title2Bold = RifloTypography.sheetTitle;

  static final TextStyle pageTitleCompact = RifloTypography.pageTitle.copyWith(
    fontSize: 34,
  );

  /// BrandMark harfi — boyut component'te size * 0.62 ile hesaplanir.
  static TextStyle brandMark(double size) => TextStyle(
    fontFamily: RifloTypography.fontFamily,
    fontSize: size * 0.62,
    fontWeight: FontWeight.w800,
    foreground: Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: RifloColors.brandGradientColors,
      ).createShader(Rect.fromLTWH(0, 0, size, size)),
  );
}

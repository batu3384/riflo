import 'dart:ui';

/// Riflo renk paleti — macOS SwiftUI `RifloKit/Sources/RifloKit/UI/Theme.swift`
/// ve `RifloMac/Sources/RifloMac/MainWindow.swift` icindeki degerlerin
/// birebir Dart karsiligi.
///
/// Donusum kurali: SwiftUI `Color(red: r, green: g, blue: b)` (0.0–1.0 double)
/// → `Color(0xFFRRGGBB)`; her kanal `(v * 255).round()`. Ornek dogrulama:
/// accent `(0.18, 0.66, 1.0)` → `(46, 168, 255)` — winapp webui'nin
/// `rgb(46, 168, 255)` degeriyle birebir ayni.
///
/// Saydam beyaz/siyah varyasyonlari SwiftUI'daki `.white.opacity(x)` /
/// `.black.opacity(x)` cagri­larindan; hiyerarsik etiket renkleri (label,
/// secondary, tertiary) macOS dark appearance'ta olculen canonical degerlerdir
/// (NSColor.labelColor — beyaz %84.7, secondary %54.9, tertiary %24.7).
abstract final class RifloColors {
  // ---- Marka (Theme.swift:9-13) ----

  /// `Color(red: 0.18, green: 0.66, blue: 1.0)`
  static const Color accent = Color(0xFF2EA8FF);

  /// `Color(red: 0.25, green: 0.86, blue: 0.95)`
  static const Color cyan = Color(0xFF40DBF2);

  /// `Color(red: 0.24, green: 0.86, blue: 0.52)`
  static const Color online = Color(0xFF3DDB85);

  /// `Color(red: 1.0, green: 0.70, blue: 0.25)`
  static const Color warning = Color(0xFFFFB240);

  /// `Color(red: 1.0, green: 0.36, blue: 0.36)`
  static const Color danger = Color(0xFFFF5C5C);

  // ---- Yuzey zeminleri ----

  /// macOS sidebar tabani — MainWindow.swift `Color(red: 0.07, green: 0.09, blue: 0.12)`.
  static const Color sidebarBase = Color(0xFF12171F);
  static const Color workspaceRail = Color(0xFF101720);
  static const Color workspacePanelTop = Color(0xFF1A2A38);
  static const Color workspacePanelBottom = Color(0xFF111A24);
  static const Color workspaceRaised = Color(0xFF24384B);
  static const Color workspaceBorder = Color(0x337188A2);

  /// Oturum/video zemini — SessionView+macOS.swift `Color.black`.
  static const Color sessionBlack = Color(0xFF000000);

  // ---- Cam (glass) katmanlari ----
  // SwiftUI `.glassEffect(.regular)` numerik deger expose etmez; dolgular
  // winapp webui'nin parity kabul gormus degerlerinden (index.html :root).
  // Blur parametreleri glass_card.dart'ta.

  /// Cam dolgu — webui `--glass: rgba(255,255,255,0.06)`.
  static const Color glassFill = Color(0x0FFFFFFF);

  /// Guclu cam dolgu (hover/interactive) — `--glass-strong: rgba(255,255,255,0.10)`.
  static const Color glassFillStrong = Color(0x1AFFFFFF);

  /// Cam kenarlik — `--glass-border: rgba(255,255,255,0.09)` + LibraryView card
  /// stroke `Color.white.opacity(0.09)`.
  static const Color glassBorder = Color(0x17FFFFFF);

  // ---- Metin hiyerarsisi (macOS dark canonical) ----

  /// Birincil metin — NSColor.labelColor dark: beyaz %84.7.
  static const Color textPrimary = Color(0xD8FFFFFF);

  /// Ikincil metin — NSColor.secondaryLabelColor dark: beyaz %54.9.
  /// SwiftUI `.foregroundStyle(.secondary)` karsiligi.
  static const Color textSecondary = Color(0x8CFFFFFF);

  /// Ucuncul metin — NSColor.tertiaryLabelColor dark: beyaz %24.7.
  static const Color textTertiary = Color(0x3FFFFFFF);

  /// Tam beyaz — SwiftUI'da acikca `.white` kullanilan yerler
  /// (kart adi, cam chip metni, secili sidebar ogesi).
  static const Color textBright = Color(0xFFFFFFFF);

  // ---- Bilesen ozel beyaz/siyah varyasyonlari (SwiftUI literal opacity) ----

  /// Sidebar secilmemis oge metni — MainWindow `Color.white.opacity(0.78)`.
  static const Color sidebarIdleText = Color(0xC7FFFFFF);

  /// Cihaz karti durum satiri + kalite anahtari secilmemis — `.white.opacity(0.72)`.
  static const Color cardSubtitle = Color(0xB8FFFFFF);

  /// Cevrimdisi durum noktasi — Theme.swift `Color.white.opacity(0.35)`.
  static const Color statusOff = Color(0x59FFFFFF);

  /// Sidebar kapali durum noktasi — MainWindow `Color.white.opacity(0.22)`.
  static const Color statusOffDim = Color(0x38FFFFFF);

  /// Sohbet balonu (karsi taraf) dolgusu + gonder butonu pasif zemini —
  /// SessionChrome `Color.white.opacity(0.10)`.
  static const Color bubbleFill = Color(0x1AFFFFFF);

  /// Sohbet giris alani zemini — `.white.opacity(0.08)`; ayrica divider/balon kenarligi.
  static const Color inputFill = Color(0x14FFFFFF);

  /// Ayarlar karti dolgusu — SettingsView `.white.opacity(0.045)`.
  static const Color settingsCardFill = Color(0x0BFFFFFF);

  /// BrandMark harf zemini — Theme.swift `Color(white: 0.16)`.
  static const Color brandMarkFill = Color(0xFF292929);

  /// BrandMark kenarligi — `.white.opacity(0.12)`.
  static const Color brandMarkBorder = Color(0x1FFFFFFF);

  /// Transfer ilerleme rayi — `.white.opacity(0.16)`.
  static const Color progressTrack = Color(0x29FFFFFF);

  /// Cihaz karti alt karartma gradyani — `[.clear, .black.opacity(0.15), .black.opacity(0.78)]`.
  static const Color cardShadeMid = Color(0x26000000);
  static const Color cardShadeBottom = Color(0xC7000000);

  /// Kart golgesi (hover degilken) — `.black.opacity(0.35)`.
  static const Color cardShadow = Color(0x59000000);

  /// Hover kenarlik durumu icin gradyan: accent→cyan (brand).
  static const List<Color> brandGradientColors = [accent, cyan];

  // ---- Mesh arka plan sabitleri (Theme.swift AmbientBackground) ----
  // Renklerin cogunlugu `glow` parametresine bagli oldugu icin hesap
  // mesh_gradient.dart icinde yapilir; burada glow'dan bagimsiz baz renkler var.

  /// Kose grisi ust — `Color(white: 0.07)`.
  static const Color meshGrayHigh = Color(0xFF121212);

  /// Merkez grisi — `Color(white: 0.06)`.
  static const Color meshGrayMid = Color(0xFF0F0F0F);

  /// Kose grisi alt — `Color(white: 0.05)`.
  static const Color meshGrayLow = Color(0xFF0D0D0D);

  /// Sol-orta lacivert — `Color(red: 0.04, green: 0.10, blue: 0.16)`.
  static const Color meshNavyLeft = Color(0xFF0A1A29);

  /// Alt-orta lacivert — `Color(red: 0.05, green: 0.09, blue: 0.16)`.
  static const Color meshNavyBottom = Color(0xFF0D1729);

  // glow'a bagli olanlar (glow=0 taban degerleri; runtime'da uzerine glow katki eklenir):
  // ust-orta   : rgb(0.04 + 0.05·glow, 0.10 + 0.06·glow, 0.20 + 0.08·glow)
  // sag-orta   : rgb(0.03,            0.12 + 0.06·glow, 0.20)

  /// Ust-orta mesh rengi glow=0 tabani.
  static const double meshTopBaseR = 0.04;
  static const double meshTopBaseG = 0.10;
  static const double meshTopBaseB = 0.20;

  /// Ust-orta glow katki katsayilari.
  static const double meshTopGlowR = 0.05;
  static const double meshTopGlowG = 0.06;
  static const double meshTopGlowB = 0.08;

  /// Sag-orta mesh rengi glow=0 tabani.
  static const double meshRightBaseR = 0.03;
  static const double meshRightBaseG = 0.12;
  static const double meshRightBaseB = 0.20;

  /// Sag-orta glow katki katsayisi (yalniz yesil kanal).
  static const double meshRightGlowG = 0.06;
}

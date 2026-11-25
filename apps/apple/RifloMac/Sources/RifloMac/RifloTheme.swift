import SwiftUI

/// Riflo tasarım sistemi v3 — Raycast/Linear disiplini.
///
/// Araştırma sentezi (muadil analizi + Apple Liquid Glass HIG + Raycast DESIGN.md):
/// - Dekorasyon yok: gradyan zemin, glow, mesh, her yerde cam — hepsi kaldırıldı.
///   Apple'ın 2025 kuralı: materyal yalnızca fonksiyonel katmanda, içerikte değil.
/// - Derinlik surface ladder'dan gelir: canvas → surface → elevated → card,
///   her katman birkaç % daha açık. Hairline border'lar yapıyı çizer.
/// - Renk yalnızca anlam taşıdığında: tek accent etkileşim için,
///   yeşil/kırmızı/amber/mavi yalnızca semantik durum için.
/// - Primary CTA beyaz pill (siyah metin) — Raycast imzası; koyu zeminde
///   en güçlü kontrast, renk gürültüsü yaratmaz.
enum RifloTheme {
    // MARK: Surface ladder (dark-first; light adaptif)

    /// En arka zemin
    static let canvas = dynamicColor(
        light: NSColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1),
        dark: NSColor(red: 0.027, green: 0.031, blue: 0.039, alpha: 1) // #07080A
    )
    /// Sidebar gibi yapısal yüzeyler
    static let surface = dynamicColor(
        light: NSColor(red: 0.945, green: 0.949, blue: 0.957, alpha: 1),
        dark: NSColor(red: 0.051, green: 0.051, blue: 0.051, alpha: 1) // #0D0D0D
    )
    /// Kart zeminleri
    static let card = dynamicColor(
        light: NSColor.white,
        dark: NSColor(red: 0.071, green: 0.071, blue: 0.071, alpha: 1) // #121212
    )
    /// Hover / raised yüzeyler
    static let elevated = dynamicColor(
        light: NSColor.white,
        dark: NSColor(red: 0.094, green: 0.094, blue: 0.094, alpha: 1) // #181818
    )

    // MARK: Hairline

    static let hairline = dynamicColor(
        light: NSColor.black.withAlphaComponent(0.09),
        dark: NSColor.white.withAlphaComponent(0.08)
    )
    static let hairlineStrong = dynamicColor(
        light: NSColor.black.withAlphaComponent(0.16),
        dark: NSColor.white.withAlphaComponent(0.16)
    )

    // MARK: Accent — tek vurgu, yalnızca etkileşim/birincil anlam

    static let accent = dynamicColor(
        light: NSColor(red: 0.039, green: 0.518, blue: 0.478, alpha: 1), // #0A847A — light'ta koyulaşmış (4.5:1)
        dark: NSColor(red: 0.176, green: 0.831, blue: 0.749, alpha: 1) // #2DD4BF
    )
    /// Accent'in yumuşak zemin varyantı — seçim durumları, rozet zeminleri
    static var accentSoft: Color { accent.opacity(0.15) }

    // MARK: Semantik — yalnızca durum anlamı

    static let online = dynamicColor(
        light: NSColor(red: 0.133, green: 0.545, blue: 0.286, alpha: 1),
        dark: NSColor(red: 0.349, green: 0.831, blue: 0.600, alpha: 1) // #59D499
    )
    static let warning = dynamicColor(
        light: NSColor(red: 0.780, green: 0.494, blue: 0.047, alpha: 1),
        dark: NSColor(red: 1.0, green: 0.773, blue: 0.200, alpha: 1) // #FFC533
    )
    static let danger = dynamicColor(
        light: NSColor(red: 0.820, green: 0.208, blue: 0.208, alpha: 1),
        dark: NSColor(red: 1.0, green: 0.380, blue: 0.380, alpha: 1) // #FF6161
    )

    // MARK: Metin skalası

    static let textPrimary = dynamicColor(
        light: NSColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1),
        dark: NSColor(red: 0.957, green: 0.957, blue: 0.965, alpha: 1) // #F4F4F6
    )
    static let textSecondary = dynamicColor(
        light: NSColor(red: 0.38, green: 0.39, blue: 0.40, alpha: 1),
        dark: NSColor(red: 0.612, green: 0.612, blue: 0.616, alpha: 1) // #9C9C9D
    )
    static let textTertiary = dynamicColor(
        light: NSColor(red: 0.55, green: 0.56, blue: 0.57, alpha: 1),
        dark: NSColor(red: 0.416, green: 0.420, blue: 0.424, alpha: 1) // #6A6B6C
    )

    // MARK: Yapı taşları

    /// Kart yüzeyi — card zemini + hairline border. Gölge yok: derinlik ladder'dan.
    struct CardSurface: ViewModifier {
        var cornerRadius: CGFloat = 10
        var hovering: Bool = false

        func body(content: Content) -> some View {
            content
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(hovering ? elevated : card)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(hovering ? hairlineStrong : hairline, lineWidth: 1)
                }
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
    }

    /// Beyaz primary buton — koyu zeminde en güçlü kontrast, Raycast imzası
    struct PrimaryButtonStyle: ButtonStyle {
        var enabled: Bool = true
        @Environment(\.colorScheme) private var scheme

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled
                    ? (scheme == .dark ? Color.black : Color.white)
                    : RifloTheme.textTertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background {
                    if enabled {
                        Capsule().fill(scheme == .dark ? Color.white : Color(white: 0.13))
                    } else {
                        Capsule()
                            .fill(RifloTheme.elevated)
                            .overlay(Capsule().strokeBorder(RifloTheme.hairline, lineWidth: 1))
                    }
                }
                .opacity(configuration.isPressed ? 0.75 : 1)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    /// Ghost/secondary buton — hairline bordered
    struct SecondaryButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    Capsule()
                        .fill(card)
                        .overlay(Capsule().strokeBorder(hairlineStrong, lineWidth: 1))
                }
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }

    /// Çevrimiçi nokta — sade, gölgesiz
    struct StatusDot: View {
        var color: Color = online
        var size: CGFloat = 8

        var body: some View {
            Circle().fill(color).frame(width: size, height: size)
        }
    }

    /// Platform ikon tile — sade yüzey, renkli değil: ikon kendisi konuşur.
    /// Raycast kuralı: doygun renk yalnızca kategori anlamı taşıyan illüstrasyonda.
    struct IconTile: View {
        let systemName: String
        var size: CGFloat = 40
        var tint: Color = textSecondary

        var body: some View {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24)
                    .fill(elevated)
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.24)
                            .strokeBorder(hairline, lineWidth: 1)
                    }
                Image(systemName: systemName)
                    .font(.system(size: size * 0.44, weight: .medium))
                    .foregroundStyle(tint)
            }
            .frame(width: size, height: size)
        }
    }

    private static func dynamicColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }))
    }
}

extension View {
    func rifloCard(cornerRadius: CGFloat = 10, hovering: Bool = false) -> some View {
        modifier(RifloTheme.CardSurface(cornerRadius: cornerRadius, hovering: hovering))
    }
}

#if os(iOS)
import SwiftUI

/// Riflo tasarım sistemi v3 — macOS ile aynı Raycast/Linear disiplini.
/// Dekorasyon yok: derinlik surface ladder'dan, renk yalnızca anlam için,
/// primary CTA beyaz pill. Ayrıntı için macOS RifloTheme dokümantasyonu.
public enum RifloTheme {
    // MARK: Surface ladder

    public static let canvas = dynamicColor(
        light: UIColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1),
        dark: UIColor(red: 0.027, green: 0.031, blue: 0.039, alpha: 1) // #07080A
    )
    public static let surface = dynamicColor(
        light: UIColor(red: 0.945, green: 0.949, blue: 0.957, alpha: 1),
        dark: UIColor(red: 0.051, green: 0.051, blue: 0.051, alpha: 1) // #0D0D0D
    )
    public static let card = dynamicColor(
        light: UIColor.white,
        dark: UIColor(red: 0.071, green: 0.071, blue: 0.071, alpha: 1) // #121212
    )
    public static let elevated = dynamicColor(
        light: UIColor.white,
        dark: UIColor(red: 0.094, green: 0.094, blue: 0.094, alpha: 1) // #181818
    )

    // MARK: Hairline

    public static let hairline = dynamicColor(
        light: UIColor.black.withAlphaComponent(0.09),
        dark: UIColor.white.withAlphaComponent(0.08)
    )
    public static let hairlineStrong = dynamicColor(
        light: UIColor.black.withAlphaComponent(0.16),
        dark: UIColor.white.withAlphaComponent(0.16)
    )

    // MARK: Accent + semantik

    public static let accent = dynamicColor(
        light: UIColor(red: 0.039, green: 0.518, blue: 0.478, alpha: 1),
        dark: UIColor(red: 0.176, green: 0.831, blue: 0.749, alpha: 1) // #2DD4BF
    )
    public static let online = dynamicColor(
        light: UIColor(red: 0.133, green: 0.545, blue: 0.286, alpha: 1),
        dark: UIColor(red: 0.349, green: 0.831, blue: 0.600, alpha: 1) // #59D499
    )
    public static let warning = dynamicColor(
        light: UIColor(red: 0.780, green: 0.494, blue: 0.047, alpha: 1),
        dark: UIColor(red: 1.0, green: 0.773, blue: 0.200, alpha: 1) // #FFC533
    )
    public static let danger = dynamicColor(
        light: UIColor(red: 0.820, green: 0.208, blue: 0.208, alpha: 1),
        dark: UIColor(red: 1.0, green: 0.380, blue: 0.380, alpha: 1) // #FF6161
    )

    // MARK: Metin skalası

    public static let textPrimary = dynamicColor(
        light: UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1),
        dark: UIColor(red: 0.957, green: 0.957, blue: 0.965, alpha: 1) // #F4F4F6
    )
    public static let textSecondary = dynamicColor(
        light: UIColor(red: 0.38, green: 0.39, blue: 0.40, alpha: 1),
        dark: UIColor(red: 0.612, green: 0.612, blue: 0.616, alpha: 1) // #9C9C9D
    )
    public static let textTertiary = dynamicColor(
        light: UIColor(red: 0.55, green: 0.56, blue: 0.57, alpha: 1),
        dark: UIColor(red: 0.416, green: 0.420, blue: 0.424, alpha: 1) // #6A6B6C
    )

    // MARK: Yapı taşları

    /// Kart yüzeyi — card zemini + hairline border
    public struct CardSurface: ViewModifier {
        public var cornerRadius: CGFloat = 12

        public func body(content: Content) -> some View {
            content
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(card)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(hairline, lineWidth: 1)
                }
        }
    }

    /// Beyaz primary buton — koyu zeminde en güçlü kontrast
    public struct PrimaryButtonStyle: ButtonStyle {
        public var enabled: Bool = true
        public init(enabled: Bool = true) { self.enabled = enabled }
        @Environment(\.colorScheme) private var scheme

        public func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(enabled
                    ? (scheme == .dark ? Color.black : Color.white)
                    : RifloTheme.textTertiary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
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

    /// İkon tile — sade yüzey
    public struct IconTile: View {
        public let systemName: String
        public var size: CGFloat = 42
        public var tint: Color = textSecondary

        public init(systemName: String, size: CGFloat = 42, tint: Color = textSecondary) {
            self.systemName = systemName
            self.size = size
            self.tint = tint
        }

        public var body: some View {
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

    /// Çevrimiçi nokta
    public struct StatusDot: View {
        public var color: Color = online
        public var size: CGFloat = 8
        public init(color: Color = online, size: CGFloat = 8) {
            self.color = color
            self.size = size
        }

        public var body: some View {
            Circle().fill(color).frame(width: size, height: size)
        }
    }

    private static func dynamicColor(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

public extension View {
    func rifloCard(cornerRadius: CGFloat = 12) -> some View {
        modifier(RifloTheme.CardSurface(cornerRadius: cornerRadius))
    }
}
#endif

#if os(iOS)
import SwiftUI

/// Riflo "Aurora" tasarım dili — macOS ile aynı premium dark glassmorphism.
/// Derin lacivert zemin, teal/cyan mesh ışıması, glass kartlar, glow durumları.
public enum RifloTheme {
    /// Canlı teal — ana marka vurgusu
    public static let accent = dynamicColor(
        light: UIColor(red: 0.047, green: 0.553, blue: 0.510, alpha: 1),
        dark: UIColor(red: 0.176, green: 0.831, blue: 0.749, alpha: 1) // #2DD4BF
    )
    /// Cyan — accent gradyanının ikinci durağı
    public static let cyan = dynamicColor(
        light: UIColor(red: 0.024, green: 0.510, blue: 0.631, alpha: 1),
        dark: UIColor(red: 0.133, green: 0.827, blue: 0.933, alpha: 1) // #22D3EE
    )
    /// Amber — birincil eylem/CTA kontrastı
    public static let cta = dynamicColor(
        light: UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        dark: UIColor(red: 0.984, green: 0.573, blue: 0.235, alpha: 1) // #FB923C
    )
    /// Çevrimiçi/güvenilen durumu
    public static let online = dynamicColor(
        light: UIColor(red: 0.086, green: 0.639, blue: 0.290, alpha: 1),
        dark: UIColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1) // #4ADE80
    )

    /// Accent gradyanı — butonlar, brand anları
    public static var accentGradient: LinearGradient {
        LinearGradient(colors: [accent, cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Derin zemin rengi
    public static let ground = dynamicColor(
        light: UIColor(red: 0.957, green: 0.969, blue: 0.976, alpha: 1),
        dark: UIColor(red: 0.027, green: 0.043, blue: 0.078, alpha: 1) // #070B14
    )

    /// Aurora mesh arka plan — köşelerden süzülen teal/cyan/indigo ışıma
    public struct AuroraBackground: View {
        @Environment(\.colorScheme) private var scheme

        public init() {}

        public var body: some View {
            ZStack {
                ground.ignoresSafeArea()
                if scheme == .dark {
                    RadialGradient(
                        colors: [Color(red: 0.078, green: 0.722, blue: 0.651).opacity(0.24), .clear],
                        center: .topLeading, startRadius: 0, endRadius: 480
                    )
                    RadialGradient(
                        colors: [Color(red: 0.133, green: 0.827, blue: 0.933).opacity(0.15), .clear],
                        center: .bottomTrailing, startRadius: 0, endRadius: 500
                    )
                    RadialGradient(
                        colors: [Color(red: 0.345, green: 0.396, blue: 0.878).opacity(0.13), .clear],
                        center: .bottomLeading, startRadius: 0, endRadius: 420
                    )
                } else {
                    RadialGradient(
                        colors: [Color(red: 0.176, green: 0.831, blue: 0.749).opacity(0.16), .clear],
                        center: .topLeading, startRadius: 0, endRadius: 440
                    )
                    RadialGradient(
                        colors: [Color(red: 0.133, green: 0.827, blue: 0.933).opacity(0.12), .clear],
                        center: .bottomTrailing, startRadius: 0, endRadius: 480
                    )
                }
            }
        }
    }

    /// Glass kart — material + ince ışıklı kenar + soft shadow
    public struct GlassCard: ViewModifier {
        public var cornerRadius: CGFloat = 16
        @Environment(\.colorScheme) private var scheme

        public func body(content: Content) -> some View {
            content
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(.ultraThinMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .fill(scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.6))
                        }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(scheme == .dark ? 0.14 : 0.5),
                                    Color.white.opacity(scheme == .dark ? 0.04 : 0.2),
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.08), radius: 12, y: 4)
        }
    }

    /// Platform ikon tile gradyanı
    public static func iconTileGradient(for platform: String) -> LinearGradient {
        let base: [Color]
        switch platform {
        case "iphone":
            base = [Color(red: 0.545, green: 0.608, blue: 0.976), Color(red: 0.396, green: 0.329, blue: 0.918)]
        case "ipad":
            base = [Color(red: 0.478, green: 0.745, blue: 0.976), Color(red: 0.290, green: 0.478, blue: 0.925)]
        default:
            base = [Color(red: 0.176, green: 0.831, blue: 0.749), Color(red: 0.047, green: 0.475, blue: 0.443)]
        }
        return LinearGradient(colors: base, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Çevrimiçi glow noktası
    public struct OnlineDot: View {
        public var size: CGFloat = 10
        public init(size: CGFloat = 10) { self.size = size }

        public var body: some View {
            Circle()
                .fill(online)
                .frame(width: size, height: size)
                .shadow(color: online.opacity(0.9), radius: 4)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 1.5))
        }
    }

    private static func dynamicColor(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

public extension View {
    /// Glass kart yüzeyi
    func rifloGlass(cornerRadius: CGFloat = 16) -> some View {
        modifier(RifloTheme.GlassCard(cornerRadius: cornerRadius))
    }
}
#endif

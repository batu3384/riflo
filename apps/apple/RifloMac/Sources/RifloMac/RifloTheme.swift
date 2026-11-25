import SwiftUI

/// Riflo "Aurora" tasarım dili — premium dark glassmorphism.
/// Derin lacivert zemin üzerinde teal/cyan mesh ışıması; glass kartlar,
/// glow durumları, digit-box PIN. Muadil uzak masaüstü araçlarının
/// (Parsec/Screens) koyu premium dilini SwiftUI materyalleriyle taşır.
/// Light mode desteklenir ama deneyim dark-first tasarlanmıştır.
enum RifloTheme {
    // MARK: Marka renkleri

    /// Canlı teal — ana marka vurgusu
    static let accent = dynamicColor(
        light: NSColor(red: 0.047, green: 0.553, blue: 0.510, alpha: 1),
        dark: NSColor(red: 0.176, green: 0.831, blue: 0.749, alpha: 1) // #2DD4BF
    )
    /// Cyan — accent gradyanının ikinci durağı
    static let cyan = dynamicColor(
        light: NSColor(red: 0.024, green: 0.510, blue: 0.631, alpha: 1),
        dark: NSColor(red: 0.133, green: 0.827, blue: 0.933, alpha: 1) // #22D3EE
    )
    /// Amber — birincil eylem/CTA kontrastı
    static let cta = dynamicColor(
        light: NSColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        dark: NSColor(red: 0.984, green: 0.573, blue: 0.235, alpha: 1) // #FB923C
    )
    /// Çevrimiçi/güvenilen durumu
    static let online = dynamicColor(
        light: NSColor(red: 0.086, green: 0.639, blue: 0.290, alpha: 1),
        dark: NSColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1) // #4ADE80
    )

    /// Accent gradyanı — butonlar, seçili durumlar, brand anları
    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accent, cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    // MARK: Aurora zemin

    /// Derin zemin rengi — aurora lekelerinin üzerine aktığı taban
    static let ground = dynamicColor(
        light: NSColor(red: 0.957, green: 0.969, blue: 0.976, alpha: 1), // #F4F7F9
        dark: NSColor(red: 0.027, green: 0.043, blue: 0.078, alpha: 1) // #070B14
    )

    /// Aurora mesh arka plan — köşelerden süzülen teal/cyan/indigo ışıma.
    /// Performanslı native radial gradyan katmanları; animasyonsuz, her boyutta çalışır.
    struct AuroraBackground: View {
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            ZStack {
                ground.ignoresSafeArea()
                if scheme == .dark {
                    RadialGradient(
                        colors: [Color(red: 0.078, green: 0.722, blue: 0.651).opacity(0.22), .clear],
                        center: .topLeading, startRadius: 0, endRadius: 520
                    )
                    RadialGradient(
                        colors: [Color(red: 0.133, green: 0.827, blue: 0.933).opacity(0.14), .clear],
                        center: .bottomTrailing, startRadius: 0, endRadius: 560
                    )
                    RadialGradient(
                        colors: [Color(red: 0.345, green: 0.396, blue: 0.878).opacity(0.12), .clear],
                        center: .bottomLeading, startRadius: 0, endRadius: 460
                    )
                } else {
                    RadialGradient(
                        colors: [Color(red: 0.176, green: 0.831, blue: 0.749).opacity(0.16), .clear],
                        center: .topLeading, startRadius: 0, endRadius: 480
                    )
                    RadialGradient(
                        colors: [Color(red: 0.133, green: 0.827, blue: 0.933).opacity(0.12), .clear],
                        center: .bottomTrailing, startRadius: 0, endRadius: 520
                    )
                }
            }
        }
    }

    // MARK: Glass yüzeyler

    /// Glass kart — material + ince ışıklı kenar + soft shadow
    struct GlassCard: ViewModifier {
        var cornerRadius: CGFloat = 14
        @Environment(\.colorScheme) private var scheme

        func body(content: Content) -> some View {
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

    static func glass(cornerRadius: CGFloat = 14) -> GlassCard {
        GlassCard(cornerRadius: cornerRadius)
    }

    // MARK: Platform tile'ları

    /// Platform ikon tile gradyanı — kartların renkli kimliği
    static func iconTileGradient(for platform: String) -> LinearGradient {
        let base: [Color]
        switch platform {
        case "iphone":
            base = [Color(red: 0.545, green: 0.608, blue: 0.976), Color(red: 0.396, green: 0.329, blue: 0.918)] // indigo-violet
        case "ipad":
            base = [Color(red: 0.478, green: 0.745, blue: 0.976), Color(red: 0.290, green: 0.478, blue: 0.925)] // sky-blue
        default:
            base = [Color(red: 0.176, green: 0.831, blue: 0.749), Color(red: 0.047, green: 0.475, blue: 0.443)] // teal
        }
        return LinearGradient(colors: base, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Çevrimiçi glow noktası — halo'lu canlılık işareti
    struct OnlineDot: View {
        var size: CGFloat = 10

        var body: some View {
            Circle()
                .fill(online)
                .frame(width: size, height: size)
                .shadow(color: online.opacity(0.9), radius: 4)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 1.5))
        }
    }

    // MARK: Yardımcı

    private static func dynamicColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }))
    }
}

extension View {
    /// Glass kart yüzeyi — RifloTheme.glass kısayolu
    func rifloGlass(cornerRadius: CGFloat = 14) -> some View {
        modifier(RifloTheme.GlassCard(cornerRadius: cornerRadius))
    }
}

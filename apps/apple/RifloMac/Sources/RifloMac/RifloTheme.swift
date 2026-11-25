import SwiftUI

/// Riflo tasarım token'ları — design-system/riflo/MASTER.md paletinin SwiftUI uyarlaması.
/// Teal primary + orange CTA; light/dark adaptif, muadil uzak masaüstü uygulamalarının
/// zengin kart dilini taşır.
enum RifloTheme {
    /// Teal — ana marka rengi (#0D9488 light / #14B8A6 dark'ta daha parlak)
    static let accent = dynamicColor(
        light: NSColor(red: 0.051, green: 0.580, blue: 0.533, alpha: 1),
        dark: NSColor(red: 0.078, green: 0.722, blue: 0.651, alpha: 1)
    )
    /// Turuncu — birincil eylem/CTA (#EA580C)
    static let cta = dynamicColor(
        light: NSColor(red: 0.918, green: 0.345, blue: 0.047, alpha: 1),
        dark: NSColor(red: 0.976, green: 0.451, blue: 0.086, alpha: 1)
    )
    /// Çevrimiçi/güvenilen durumu
    static let online = dynamicColor(
        light: NSColor(red: 0.133, green: 0.639, blue: 0.318, alpha: 1),
        dark: NSColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1)
    )

    /// Platform ikon tile gradyanı — kartların renkli kimliği
    static func iconTileGradient(for platform: String) -> LinearGradient {
        let base: [Color]
        switch platform {
        case "iphone", "ipad":
            base = [Color(red: 0.478, green: 0.545, blue: 0.976), Color(red: 0.345, green: 0.396, blue: 0.878)]
        default:
            base = [Color(red: 0.078, green: 0.690, blue: 0.635), Color(red: 0.047, green: 0.475, blue: 0.443)]
        }
        return LinearGradient(colors: base, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Kart arka planı — yumuşak zemin, sistemle uyumlu
    static let cardBackground = dynamicColor(
        light: NSColor.white.withAlphaComponent(0.8),
        dark: NSColor.white.withAlphaComponent(0.07)
    )

    private static func dynamicColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }))
    }
}

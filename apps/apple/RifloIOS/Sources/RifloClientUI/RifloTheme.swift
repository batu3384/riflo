#if os(iOS)
import SwiftUI

/// Riflo tasarım token'ları — macOS ile aynı palet (design-system/riflo/MASTER.md).
/// Teal primary + orange CTA; light/dark adaptif UIColor dynamic provider ile.
public enum RifloTheme {
    public static let accent = dynamicColor(
        light: UIColor(red: 0.051, green: 0.580, blue: 0.533, alpha: 1),
        dark: UIColor(red: 0.078, green: 0.722, blue: 0.651, alpha: 1)
    )
    public static let cta = dynamicColor(
        light: UIColor(red: 0.918, green: 0.345, blue: 0.047, alpha: 1),
        dark: UIColor(red: 0.976, green: 0.451, blue: 0.086, alpha: 1)
    )
    public static let online = dynamicColor(
        light: UIColor(red: 0.133, green: 0.639, blue: 0.318, alpha: 1),
        dark: UIColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1)
    )

    public static func iconTileGradient(for platform: String) -> LinearGradient {
        let base: [Color]
        switch platform {
        case "iphone", "ipad":
            base = [Color(red: 0.478, green: 0.545, blue: 0.976), Color(red: 0.345, green: 0.396, blue: 0.878)]
        default:
            base = [Color(red: 0.078, green: 0.690, blue: 0.635), Color(red: 0.047, green: 0.475, blue: 0.443)]
        }
        return LinearGradient(colors: base, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func dynamicColor(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}
#endif

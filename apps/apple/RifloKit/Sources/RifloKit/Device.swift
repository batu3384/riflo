import Foundation
import RifloCore

/// Cihazın türü — ikon ve metinler buna göre seçilir.
public enum DevicePlatform: String, Sendable, Codable, CaseIterable {
    case mac, windows, iphone, ipad, linux, unknown

    /// mDNS `os` alanı (Rust `std::env::consts::OS`) + cihaz adı ipucu.
    init(txt: String?, name: String) {
        switch txt {
        case "macos": self = .mac
        case "windows": self = .windows
        case "linux": self = .linux
        case "ios": self = name.localizedCaseInsensitiveContains("ipad") ? .ipad : .iphone
        default:
            let lower = name.lowercased()
            if lower.contains("mac") { self = .mac }
            else if lower.contains("ipad") { self = .ipad }
            else if lower.contains("iphone") { self = .iphone }
            else if lower.contains("pc") || lower.contains("windows") || lower.contains("desktop-") { self = .windows }
            else { self = .unknown }
        }
    }

    public var label: String {
        switch self {
        case .mac: "Mac"
        case .windows: "Windows"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        case .linux: "Linux"
        case .unknown: L10n.s("Bilgisayar")
        }
    }
}

/// Kullanıcının gördüğü tek cihaz kavramı: ağda bulunan ve eşleşilmiş kayıtların birleşimi.
/// Eski arayüzde aynı cihaz "Ağdaki" ve "Güvenilen" olarak iki ayrı listede çıkıyordu.
public struct Device: Identifiable, Hashable, Sendable {
    public struct LanAddress: Hashable, Sendable {
        public let ip: String
        public let port: UInt16
    }

    public let id: String
    public var name: String
    public var platform: DevicePlatform
    public var lanAddress: LanAddress?
    public var isPaired: Bool
    public var pairedAt: Date?
    public var lastUsed: Date?
    public var canWake: Bool

    public var isOnline: Bool { lanAddress != nil }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? platform.label : trimmed
    }

    /// SF Symbol — Mac modeli addan tahmin edilir.
    public static func macSymbol(forName name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("macbook") { return "laptopcomputer" }
        if lower.contains("mini") { return "macmini" }
        if lower.contains("studio") { return "macstudio" }
        if lower.contains("pro") { return "macpro.gen3" }
        return "desktopcomputer"
    }

    /// SF Symbol — platform ve varsa model ipucuyla.
    public var symbol: String {
        switch platform {
        case .mac: return Self.macSymbol(forName: name)
        case .windows: return "pc"
        case .iphone: return "iphone"
        case .ipad: return "ipad"
        case .linux: return "server.rack"
        case .unknown: return "display"
        }
    }

    public var shortId: String {
        id.count > 8 ? "\(id.prefix(4))…\(id.suffix(4))" : id
    }

    /// Çekirdeğe giden bağlantı tanımı. LAN adresi yoksa `0.0.0.0` çekirdeği
    /// relay + delik açma (internet) yoluna yönlendirir.
    var connectTarget: DiscoveredDevice {
        DiscoveredDevice(
            peerId: id,
            name: name,
            ip: lanAddress?.ip ?? "0.0.0.0",
            port: lanAddress?.port ?? 0
        )
    }
}

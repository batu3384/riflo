import SwiftUI

/// Riflo tasarım dili: sistem malzemeleri + Liquid Glass, tek vurgu rengi,
/// bol boşluk. Özel renkler yalnızca durum bildirir.
public enum Riflo {
    public static let accent = Color(red: 0.24, green: 0.52, blue: 1.0)
    public static let online = Color(red: 0.20, green: 0.78, blue: 0.45)
    public static let warning = Color.orange
    public static let danger = Color.red

    public static let cardRadius: CGFloat = 18
    public static let previewAspect: CGFloat = 16.0 / 10.0

    @MainActor static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.unitsStyle = .full
        return formatter
    }()

    @MainActor public static func relativeString(_ date: Date) -> String {
        relative.localizedString(for: date, relativeTo: .now)
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

/// Cihazın durum satırı: "Çevrimiçi · Yerel ağ", "Son bağlantı 2 saat önce".
@MainActor extension Device {
    public var statusText: String {
        if isOnline { return isPaired ? "Hazır · Yerel ağ" : "Yakında · eşleşmemiş" }
        if let lastUsed { return "Son bağlantı \(Riflo.relativeString(lastUsed))" }
        return "İnternet üzerinden bağlanılabilir"
    }
}

struct StatusDot: View {
    let online: Bool
    var body: some View {
        Circle()
            .fill(online ? Riflo.online : Color.secondary.opacity(0.45))
            .frame(width: 8, height: 8)
            .overlay(Circle().stroke(.background, lineWidth: 1.5))
            .accessibilityLabel(online ? "Çevrimiçi" : "Çevrimdışı")
    }
}

/// Son oturum karesi ya da cihaz türüne özgü sakin bir zemin.
struct DevicePreview: View {
    let device: Device
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                LinearGradient(
                    colors: [Riflo.accent.opacity(0.28), Color.purple.opacity(0.16), Color.black.opacity(0.10)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                Image(systemName: device.symbol)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            }
        }
        .aspectRatio(Riflo.previewAspect, contentMode: .fit)
        .clipped()
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: .rifloPreviewUpdated)) { note in
            if note.object == nil || note.object as? String == device.id { load() }
        }
    }

    private func load() {
        image = PreviewStore.image(peerId: device.id)
    }
}

/// Bölüm başlığı — sade, büyük harfsiz.
struct SectionHeader: View {
    let title: String
    var detail: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.semibold))
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

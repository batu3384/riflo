import SwiftUI

/// Riflo görsel dili — uygulama ikonundan türetildi: grafit zemin, camgöbeği/mavi
/// cam vurgu. Cam yalnızca etkileşimli yüzeylerde; renk yalnızca marka ve durum için.
public enum Riflo {
    public static let accent = Color(red: 0.18, green: 0.66, blue: 1.0)
    public static let cyan = Color(red: 0.25, green: 0.86, blue: 0.95)
    public static let online = Color(red: 0.24, green: 0.86, blue: 0.52)
    public static let warning = Color(red: 1.0, green: 0.70, blue: 0.25)
    public static let danger = Color(red: 1.0, green: 0.36, blue: 0.36)

    public static let brand = LinearGradient(colors: [accent, cyan], startPoint: .topLeading, endPoint: .bottomTrailing)

    public static let cardRadius: CGFloat = 22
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

    /// Her cihaza sabit, kendine özgü bir renk tonu (kimlikten türetilir).
    static func hue(for id: String) -> Double {
        let sum = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return 0.50 + Double(sum % 1000) / 1000.0 * 0.32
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

@MainActor extension Device {
    public var statusText: String {
        if isOnline { return isPaired ? "Hazır · Yerel ağ" : "Yakında · eşleşmemiş" }
        if let lastUsed { return "Son bağlantı \(Riflo.relativeString(lastUsed))" }
        return "İnternet üzerinden"
    }
}

/// Uygulamanın arka planı: grafit zemin üzerinde marka renklerinde çok hafif,
/// yavaş hareket eden ışık. Okunabilirliği bozmaz; boş ekranları canlı tutar.
public struct AmbientBackground: View {
    public init() {}

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let drift = Float(sin(t / 9) * 0.08)
            let drift2 = Float(cos(t / 11) * 0.08)
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [0.5 + drift, 0], [1, 0],
                    [0, 0.5 - drift2], [0.5 + drift2, 0.5 + drift], [1, 0.5 + drift2],
                    [0, 1], [0.5 - drift, 1], [1, 1]
                ],
                colors: [
                    Color(white: 0.07), Color(red: 0.05, green: 0.12, blue: 0.20), Color(white: 0.07),
                    Color(red: 0.04, green: 0.10, blue: 0.16), Color(white: 0.06), Color(red: 0.03, green: 0.14, blue: 0.18),
                    Color(white: 0.05), Color(red: 0.05, green: 0.09, blue: 0.15), Color(white: 0.05)
                ]
            )
        }
        .ignoresSafeArea()
    }
}

/// Parlayan durum noktası — çevrimiçi cihazlarda hafifçe nefes alır.
struct StatusDot: View {
    let online: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            if online {
                Circle()
                    .fill(Riflo.online.opacity(0.45))
                    .frame(width: 14, height: 14)
                    .scaleEffect(pulse ? 1.0 : 0.5)
                    .opacity(pulse ? 0 : 0.9)
            }
            Circle()
                .fill(online ? Riflo.online : Color.white.opacity(0.35))
                .frame(width: 7, height: 7)
                .shadow(color: online ? Riflo.online.opacity(0.8) : .clear, radius: 4)
        }
        .frame(width: 14, height: 14)
        .onAppear {
            guard online else { return }
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulse = true }
        }
        .accessibilityLabel(online ? "Çevrimiçi" : "Çevrimdışı")
    }
}

/// Son oturum karesi; yoksa cihaza özgü renkte örgü gradyan + büyük cihaz simgesi.
struct DevicePreview: View {
    let device: Device
    @State private var image: PlatformImage?

    var body: some View {
        // sabit 16:10 çerçeve; görüntü taşmadan doldurur (4:3 kare kartı büyütmesin)
        Color.clear
            .aspectRatio(Riflo.previewAspect, contentMode: .fit)
            .overlay { content }
            .clipped()
            .onAppear(perform: load)
            .onReceive(NotificationCenter.default.publisher(for: .rifloPreviewUpdated)) { note in
                if note.object == nil || note.object as? String == device.id { load() }
            }
    }

    @ViewBuilder private var content: some View {
        ZStack {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                let hue = Riflo.hue(for: device.id)
                MeshGradient(
                    width: 2, height: 2,
                    points: [[0, 0], [1, 0], [0, 1], [1, 1]],
                    colors: [
                        Color(hue: hue, saturation: 0.75, brightness: 0.55),
                        Color(hue: hue + 0.08, saturation: 0.6, brightness: 0.32),
                        Color(hue: hue - 0.06, saturation: 0.7, brightness: 0.22),
                        Color(hue: hue + 0.04, saturation: 0.8, brightness: 0.12)
                    ]
                )
                Image(systemName: device.symbol)
                    .font(.system(size: 54, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
            }
        }
    }

    private func load() {
        withAnimation(.easeOut(duration: 0.3)) { image = PreviewStore.image(peerId: device.id) }
    }
}

struct SectionHeader: View {
    let title: String
    var detail: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .lineLimit(1)
                .fixedSize()
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
    }
}

/// Cam kapsül etiket — durum ve meta bilgisi için.
struct GlassChip: View {
    let text: String
    var symbol: String?
    var tint: Color?

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: symbol == "circle.fill" ? 7 : 10, weight: .bold))
                    .foregroundStyle(tint ?? .white)
            }
            Text(text).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .foregroundStyle(.white)
        .glassEffect(tint.map { .regular.tint($0.opacity(0.35)) } ?? .regular, in: .capsule)
    }
}

/// Marka işareti: uygulama ikonu varsa o, yoksa gradyanlı "R".
public struct BrandMark: View {
    var size: CGFloat
    public init(size: CGFloat = 28) { self.size = size }

    public var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Color(white: 0.16))
            .overlay {
                Text("R")
                    .font(.system(size: size * 0.62, weight: .heavy, design: .rounded))
                    .foregroundStyle(Riflo.brand)
            }
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
            .frame(width: size, height: size)
            .shadow(color: Riflo.accent.opacity(0.35), radius: size * 0.3)
    }
}

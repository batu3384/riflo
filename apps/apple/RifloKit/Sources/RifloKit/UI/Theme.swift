import SwiftUI
#if os(macOS)
import AppKit
#endif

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
        relative.locale = Locale(identifier: L10n.active == "tr" ? "tr_TR" : "en_US")
        return relative.localizedString(for: date, relativeTo: .now)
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
        if isOnline { return isPaired ? L10n.s("Hazır · Yerel ağ") : L10n.s("Yakında · eşleşmemiş") }
        if let lastUsed { return L10n.f("Son bağlantı %@", Riflo.relativeString(lastUsed)) }
        return L10n.s("İnternet üzerinden")
    }
}

/// Uygulamanın arka planı: grafit zemin üzerinde marka renklerinde çok hafif,
/// yavaş hareket eden ışık. Drift 9–13 saniye sürdüğü için 4 kare/sn yeter;
/// uygulama önde değilken veya azaltılmış harekette sabit durur.
public struct AmbientBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        let living = !reduceMotion && scenePhase == .active
        Group {
            if living {
                TimelineView(.animation(minimumInterval: 0.25)) { context in
                    mesh(at: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                mesh(at: 0)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func mesh(at time: TimeInterval) -> some View {
        let drift = Float(sin(time / 9) * 0.08)
        let drift2 = Float(cos(time / 11) * 0.08)
        let glow = (sin(time / 13) + 1) / 2
        return MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5 + drift, 0], [1, 0],
                [0, 0.5 - drift2], [0.5 + drift2, 0.5 + drift], [1, 0.5 + drift2],
                [0, 1], [0.5 - drift, 1], [1, 1]
            ],
            colors: [
                Color(white: 0.07),
                Color(red: 0.04 + 0.05 * glow, green: 0.10 + 0.06 * glow, blue: 0.20 + 0.08 * glow),
                Color(white: 0.07),
                Color(red: 0.04, green: 0.10, blue: 0.16),
                Color(white: 0.06),
                Color(red: 0.03, green: 0.12 + 0.06 * glow, blue: 0.20),
                Color(white: 0.05),
                Color(red: 0.05, green: 0.09, blue: 0.16),
                Color(white: 0.05)
            ]
        )
    }
}

/// Parlayan durum noktası — çevrimiçi cihazlarda hafifçe nefes alır.
struct StatusDot: View {
    let online: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        .onAppear { startPulse() }
        .onChange(of: online) { _, _ in startPulse() }
        .accessibilityLabel(online ? L10n.s("Çevrimiçi") : L10n.s("Çevrimdışı"))
    }

    private func startPulse() {
        guard online, !reduceMotion else {
            pulse = false
            return
        }
        withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulse = true }
    }
}

/// Cihaz görseli — ekran içeriği gösterilmez. Ürün fotoğrafı düzeni: koyu zemin,
/// cihaza özgü renkte yumuşak spot ışık, cihazın altında zemin gölgesi.
struct DevicePreview: View {
    let device: Device

    var body: some View {
        let hue = Riflo.hue(for: device.id)
        Color.clear
            .aspectRatio(Riflo.previewAspect, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    let side = min(geometry.size.width, geometry.size.height)
                    ZStack {
                        LinearGradient(colors: [Color(white: 0.13), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
                        RadialGradient(
                            colors: [Color(hue: hue, saturation: 0.55, brightness: device.isOnline ? 0.55 : 0.28).opacity(0.85), .clear],
                            center: UnitPoint(x: 0.5, y: 0.42), startRadius: 4, endRadius: side * 0.75
                        )
                        Ellipse()
                            .fill(.black.opacity(0.55))
                            .frame(width: side * 0.62, height: side * 0.07)
                            .blur(radius: side * 0.03)
                            .offset(y: side * 0.27)
                        Image(systemName: device.symbol)
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.ultraLight)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(
                                LinearGradient(colors: [.white, Color(white: 0.72)], startPoint: .top, endPoint: .bottom)
                            )
                            .frame(width: side * 0.58, height: side * 0.42)
                            .shadow(color: .black.opacity(0.45), radius: side * 0.04, y: side * 0.03)
                            .offset(y: -side * 0.02)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .clipped()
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

extension View {
    /// macOS kaydırınca üst kenarda çizgi bırakır. Çubuğu kapatmaz; sohbetin kaydırması durur.
    @ViewBuilder public func rifloHideScrollLine() -> some View {
        #if os(macOS)
        self.scrollEdgeEffectStyle(.hard, for: .top)
            .scrollEdgeEffectHidden(true, for: .top)
            .scrollIndicators(.hidden)
        #else
        self
        #endif
    }
}

/// Marka işareti. Paketlenmiş uygulamada dock ikonunun kendisi; ikon yoksa gradyanlı "R".
public struct BrandMark: View {
    var size: CGFloat
    public init(size: CGFloat = 28) { self.size = size }

    public var body: some View {
        mark
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            .shadow(color: Riflo.accent.opacity(0.35), radius: size * 0.25)
            .accessibilityLabel("Riflo")
    }

    @ViewBuilder private var mark: some View {
        #if os(macOS)
        if let icon = NSApp.applicationIconImage, icon.size.width > 1 {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaleEffect(1.22)
        } else {
            letter
        }
        #else
        letter
        #endif
    }

    private var letter: some View {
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
    }
}

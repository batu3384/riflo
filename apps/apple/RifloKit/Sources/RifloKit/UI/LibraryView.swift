import SwiftUI

/// Ana ekran: cihazlarınız. Tek dokunuşla bağlan; eşleşmemiş cihaz için kod
/// sorulur, ardından oturum hemen açılır.
public struct LibraryView: View {
    @Bindable var directory: DeviceDirectory
    let banner: AnyView?
    let onOpen: (RemoteSession) -> Void
    var showsBackdrop: Bool = true
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @State private var filter: Filter = .all
    @State private var pairing: Device?
    @State private var connectById = false
    @State private var scanning = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// İlk mDNS browse'ın ısınma penceresi — discovery hiç durmadığı için
    /// bu yalnızca başlangıç ısınmasını temsil eder, kalıcı "tarama aktif" durumu değildir.
    private static let scanWarmupSeconds: TimeInterval = 4

    enum Filter: String, CaseIterable, Identifiable {
        case all = "Tümü", online = "Çevrimiçi", mac = "Mac", windows = "Windows"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .all: "square.grid.2x2"
            case .online: "dot.radiowaves.left.and.right"
            case .mac: "apple.logo"
            case .windows: "pc"
            }
        }
    }

    /// Grid giriş gecikmesi kimlik yerine sıraya bağlanır; ForEach kimliği yine cihaz kimliğidir.
    private struct IndexedDevice: Identifiable {
        let index: Int
        let device: Device
        var id: String { device.id }
    }

    public init(directory: DeviceDirectory, banner: AnyView? = nil, showsBackdrop: Bool = true, onOpen: @escaping (RemoteSession) -> Void) {
        self.directory = directory
        self.banner = banner
        self.showsBackdrop = showsBackdrop
        self.onOpen = onOpen
    }

    private var paired: [Device] {
        directory.pairedDevices.filter { device in
            switch filter {
            case .all: true
            case .online: device.isOnline
            case .mac: device.platform == .mac
            case .windows: device.platform == .windows
            }
        }
    }

    private var compact: Bool { sizeClass == .compact }

    private var columns: [GridItem] {
        compact
            ? [GridItem(.flexible(), spacing: 16)]
            : [GridItem(.adaptive(minimum: 270, maximum: 380), spacing: 22)]
    }

    public var body: some View {
        let _ = appLanguage
        ZStack {
            if showsBackdrop { AmbientBackground() }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    if let banner { banner }
                    if directory.status == .ready { remoteEntry }
                    switch directory.status {
                    case .starting:
                        StartingView()
                    case .failed(let message):
                        ContentUnavailableView("\(L10n.s("Riflo başlatılamadı"))", systemImage: "exclamationmark.triangle", description: Text(message))
                    case .ready:
                        EmptyStateGate(empty: directory.devices.isEmpty) {
                            EmptyLibrary()
                        } content: {
                            VStack(alignment: .leading, spacing: 26) {
                                if !directory.nearbyDevices.isEmpty { nearby }
                                if !directory.pairedDevices.isEmpty { library }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, compact ? 18 : 34)
                .padding(.top, compact ? 8 : 26)
                .padding(.bottom, 40)
                .frame(maxWidth: 1400)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.hard, for: .top)
            .rifloHideScrollLine()
        }
        .preferredColorScheme(.dark)
        .task(id: directory.discoveryStartedAt) {
            scanning = false
            guard directory.status == .ready, let startedAt = directory.discoveryStartedAt else { return }
            let remaining = Self.scanWarmupSeconds - Date().timeIntervalSince(startedAt)
            guard remaining > 0 else { return }
            scanning = true
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            scanning = false
        }
        .alert("\(L10n.s("Cihaz unutulsun mu?"))", isPresented: Binding(
            get: { forgetting != nil },
            set: { if !$0 { forgetting = nil } }
        )) {
            Button("\(L10n.s("Vazgeç"))", role: .cancel) { forgetting = nil }
            Button("\(L10n.s("Unut"))", role: .destructive) {
                if let device = forgetting { directory.forget(device) }
                forgetting = nil
            }
        } message: {
            Text(L10n.f("%@ ile eşleşme kaldırılır. Tekrar bağlanmak için karşı cihazda yeni bir eşleştirme kodu gerekir.", forgetting?.displayName ?? ""))
        }
        .alert("\(L10n.s("Uyandırma"))", isPresented: Binding(
            get: { wakeNotice != nil },
            set: { if !$0 { wakeNotice = nil } }
        )) {
            Button("\(L10n.s("Tamam"))", role: .cancel) { wakeNotice = nil }
        } message: {
            Text(L10n.s(wakeNotice ?? ""))
        }
        .sheet(item: $pairing) { device in
            PairingSheet(directory: directory, device: device) { paired in
                pairing = nil
                if let session = directory.connect(paired) { onOpen(session) }
            }
        }
        .sheet(isPresented: $connectById) {
            ConnectByIdSheet(directory: directory) { session in
                connectById = false
                onOpen(session)
            }
        }
    }

    // MARK: Bölümler

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.s("Cihazlarınız"))
                .font(.system(size: compact ? 34 : 40, weight: .bold, design: .rounded))
            let pairedOnline = directory.pairedDevices.filter(\.isOnline).count
            let anyOnline = directory.devices.contains(where: \.isOnline)
            HStack(spacing: 8) {
                if directory.status == .ready {
                    StatusDot(online: anyOnline)
                    Text(summary(pairedOnline: pairedOnline))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    scanningIndicator
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Header'daki küçük tarama nabzı. Sabit çerçeve, kaybolurken özet metnini
    /// kaydırmaz; görünüm hiyerarşisinden çıktığı için animasyon pencere bitince durur.
    private var scanningIndicator: some View {
        ZStack {
            if scanning {
                ScanningPulse()
                    .transition(.opacity)
            }
        }
        .frame(width: 14, height: 14)
        .animation(.snappy(duration: 0.28), value: scanning)
        .accessibilityHidden(!scanning)
    }

    /// Farklı ağdaki cihaza bağlanma girişi — araç çubuğundaki simge tek başına bulunmuyordu.
    private var remoteEntry: some View {
        Button {
            connectById = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Riflo.brand)
                    .frame(width: 40, height: 40)
                    .glassEffect(.regular, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("Başka ağdaki cihaza bağlan")).font(.headline)
                    Text(L10n.s("Evden uzaktayken veya hücresel veride — QR ya da kimlikle, uçtan uca şifreli"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(12)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("riflo-remote-entry")
    }

    private func summary(pairedOnline: Int) -> String {
        let total = directory.pairedDevices.count
        if total == 0 {
            let nearby = directory.nearbyDevices.count
            return nearby > 0 ? L10n.f("Yakında %d cihaz bulundu", nearby) : L10n.s("Ağ taranıyor")
        }
        return L10n.f("%d cihaz · %d çevrimiçi", total, pairedOnline)
    }

    private var nearby: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                RadarIcon().frame(width: 18, height: 18)
                SectionHeader(title: L10n.s("Yakında bulundu"), detail: L10n.s("Eşleşmek için dokunun"))
            }
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(directory.nearbyDevices) { device in
                        NearbyPill(device: device) { pairing = device }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    SectionHeader(title: L10n.s("Kayıtlı cihazlar"))
                    filterBar
                }
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: L10n.s("Kayıtlı cihazlar"))
                    ScrollView(.horizontal) { filterBar.padding(.vertical, 2) }
                        .scrollIndicators(.hidden)
                        .scrollClipDisabled()
                }
            }
            if paired.isEmpty {
                VStack(spacing: 12) {
                    Text(L10n.s("Bu filtrede cihaz yok."))
                        .foregroundStyle(.secondary)
                    Button("\(L10n.s("Tüm cihazları göster"))") {
                        selectFilter(.all)
                    }
                    .buttonStyle(.glass)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .transition(.opacity)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                    ForEach(paired.enumerated().map { IndexedDevice(index: $0.offset, device: $0.element) }) { item in
                        DeviceCard(device: item.device, session: directory.sessions[item.device.id], compact: compact, action: { open(item.device) }, cardMenu: { menu(for: item.device) })
                            .contextMenu { menu(for: item.device) }
                            .cardEntrance(index: item.index)
                            .transition(.opacity)
                    }
                }
                // Yalnızca kimlik/sıra değişimi grid hareketini tetikler; online
                // yazısı veya son-kullanım zamanı güncellenince kartlar yeniden zıplamaz.
                .animation(.snappy(duration: 0.28), value: paired.map(\.id))
                .transition(.opacity)
            }
        }
    }

    private var filterBar: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Filter.allCases) { item in
                    Button {
                        selectFilter(item)
                    } label: {
                        Label(L10n.s(item.rawValue), systemImage: item.symbol)
                            .labelStyle(.titleOnly)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 11).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .foregroundStyle(filter == item ? .white : .secondary)
                    .glassEffect(filter == item ? .regular.tint(Riflo.accent.opacity(0.55)).interactive() : .regular.interactive(), in: .capsule)
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for device: Device) -> some View {
        Button("\(L10n.s("Bağlan"))", systemImage: "play.fill") { open(device) }
        if device.canWake && !device.isOnline {
            Button("\(L10n.s("Uyandır"))", systemImage: "power") {
                wakeNotice = directory.wake(device)
                    ? L10n.s("Uyandırma paketi gönderildi. Cihaz açılırsa listede belirir.")
                    : L10n.s("Bu cihaz uzaktan uyandırılamıyor. Karşı Mac'te Riflo bir kez açıkken eşleşmiş olmalı.")
            }
        }
        Divider()
        Button("\(L10n.s("Cihazı unut"))", systemImage: "trash", role: .destructive) { forgetting = device }
    }

    @State private var forgetting: Device?
    @State private var wakeNotice: String?

    private var forgetAlert: some View {
        EmptyView()
    }

    /// Tüm filtre değişimleri aynı hareket dilinden geçer — chip ve boş-filtre
    /// sıfırlama butonu ayrı animasyon kararları taşımaz.
    private func selectFilter(_ item: Filter) {
        guard filter != item else { return }
        withAnimation(.snappy(duration: 0.28)) { filter = item }
    }

    private func open(_ device: Device) {
        guard device.isPaired else {
            pairing = device
            return
        }
        if let session = directory.connect(device) { onOpen(session) }
    }
}

// MARK: - Kart

struct DeviceCard<CardMenu: View>: View {
    let device: Device
    let session: RemoteSession?
    var compact = false
    let action: () -> Void
    @ViewBuilder let cardMenu: CardMenu
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: action) { face }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(device.displayName)
                .accessibilityValue(device.statusText)
                .accessibilityHint(L10n.s("Bağlanır"))
                .accessibilityIdentifier("device-\(device.id)")
            Menu { cardMenu } label: {
                Image(systemName: "ellipsis")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .menuIndicator(.hidden)
            .padding(.trailing, 70)
            .padding(.bottom, 14)
            .accessibilityLabel(L10n.s("Cihaz eylemleri"))
            .accessibilityIdentifier("device-menu-\(device.id)")
        }
        .scaleEffect(hovering ? 1.02 : 1)
        .onHover { value in withAnimation(.spring(duration: 0.28, bounce: 0.25)) { hovering = value } }
    }

    private var face: some View {
        ZStack(alignment: .bottomLeading) {
            DevicePreview(device: device)
                .saturation(device.isOnline ? 1 : 0.25)
                .brightness(device.isOnline ? 0 : -0.08)
            LinearGradient(
                colors: [.clear, .black.opacity(0.15), .black.opacity(0.78)],
                startPoint: .center, endPoint: .bottom
            )
            VStack(alignment: .leading) {
                HStack {
                    Image(systemName: device.symbol)
                        .font(.callout.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .foregroundStyle(.white)
                        .glassEffect(.regular, in: .circle)
                    Spacer()
                    if session?.isAlive == true {
                        GlassChip(text: L10n.s("Etkin"), symbol: "play.fill", tint: Riflo.accent)
                    } else if device.isOnline {
                        GlassChip(text: L10n.s("Çevrimiçi"), symbol: "circle.fill", tint: Riflo.online)
                    }
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.displayName)
                            .font(.system(compact ? .title3 : .headline, design: .rounded).weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(device.statusText)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Color.clear.frame(width: 44, height: 44)
                    Image(systemName: "play.fill")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.tint(Riflo.accent.opacity(0.75)).interactive(), in: .circle)
                        .opacity(hovering || compact ? 1 : 0)
                        .scaleEffect(hovering || compact ? 1 : 0.7)
                }
            }
            .padding(14)
        }
        .clipShape(RoundedRectangle(cornerRadius: Riflo.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Riflo.cardRadius, style: .continuous)
                .strokeBorder(
                    hovering ? AnyShapeStyle(Riflo.brand) : AnyShapeStyle(Color.white.opacity(0.09)),
                    lineWidth: hovering ? 1.5 : 1
                )
        }
        .shadow(color: hovering ? Riflo.accent.opacity(0.35) : .black.opacity(0.35), radius: hovering ? 24 : 12, y: hovering ? 10 : 6)
        .contentShape(RoundedRectangle(cornerRadius: Riflo.cardRadius))
    }
}

/// Yakında bulunan, eşleşmemiş cihaz — kompakt cam kapsül.
private struct NearbyPill: View {
    let device: Device
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: device.symbol)
                    .font(.title3)
                    .frame(width: 42, height: 42)
                    .background(Riflo.brand.opacity(0.25), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.displayName).font(.headline).lineLimit(1)
                    Text(device.platform.label + L10n.s(" · yerel ağ")).font(.caption).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.8)
                }
                Text(L10n.s("Eşleş"))
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .foregroundStyle(.white)
                    .background(Riflo.brand, in: Capsule())
            }
            .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 8)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(device.displayName)
        .accessibilityValue(device.statusText)
        .accessibilityHint(L10n.s("Eşleştirme kodu sorar"))
        .accessibilityIdentifier("device-\(device.id)")
    }
}

/// Basınca hafifçe küçülen, yaylı geri dönen buton davranışı.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.22, bounce: 0.3), value: configuration.isPressed)
    }
}

/// Kartların ilk görünümü — layout yerinde kalır, yalnızca opacity+scale yumuşatılır.
/// Gecikme ilk birkaç kartla sınırlı; cihaz sayısı artsa da kuyruk uzamaz.
private struct CardEntrance: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.96)
            .onAppear {
                guard !appeared else { return }
                if reduceMotion {
                    appeared = true
                    return
                }
                let delay = Double(min(index, 5)) * 0.04
                withAnimation(.spring(duration: 0.42, bounce: 0.1).delay(delay)) {
                    appeared = true
                }
            }
    }
}

private extension View {
    func cardEntrance(index: Int) -> some View {
        modifier(CardEntrance(index: index))
    }
}

/// Header'daki ilk-tarama penceresinin mikro göstergesi — tek yayılan halka.
/// Büyük boş-durum radarından ayrıdır; discovery hiç durmadığı için yalnızca
/// ısınma süresince hiyerarşide kalır.
private struct ScanningPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Riflo.cyan.opacity(0.6), lineWidth: 1)
                .scaleEffect(pulse ? 1.35 : 0.45)
                .opacity(pulse ? 0 : 0.9)
            Circle()
                .fill(Riflo.cyan)
                .frame(width: 4, height: 4)
        }
        .onAppear {
            if !reduceMotion {
                withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulse = true }
            }
        }
        .accessibilityLabel(L10n.s("Ağ taranıyor"))
    }
}

/// Yayılan halkalarla tarama simgesi.
struct RadarIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false
    var body: some View {
        ZStack {
            ForEach(0..<2) { index in
                Circle()
                    .stroke(Riflo.cyan.opacity(0.7), lineWidth: 1.2)
                    .scaleEffect(phase ? 1.6 : 0.4)
                    .opacity(phase ? 0 : 1)
                    .animation(.easeOut(duration: 2).repeatForever(autoreverses: false).delay(Double(index)), value: phase)
            }
            Circle().fill(Riflo.cyan).frame(width: 6, height: 6)
        }
        .onAppear { if !reduceMotion { phase = true } }
    }
}

// MARK: - Boş durum kapısı

/// Boş kütüphane radarının minimum görünme süresi. Süre ölçümü görünümde;
/// geçiş kararları burada küçük ve doğrudan test edilebilir tutulur.
struct EmptyStateGateModel {
    private(set) var showsEmpty: Bool
    private var minimumElapsed = false
    private var exitPending = false

    init(empty: Bool) {
        showsEmpty = empty
    }

    /// true dönerse yeni bir boş episode başladı — görünüm minimum-süre sayacını yeniden kurar.
    @discardableResult
    mutating func update(empty: Bool) -> Bool {
        if empty {
            // Boş duruma dönmekte bekleme yok; sayaç hâlâ aynı episode'daysa çıkışı iptal et.
            exitPending = false
            guard !showsEmpty else { return false }
            showsEmpty = true
            minimumElapsed = false
            return true
        }
        guard showsEmpty else { return false }
        if minimumElapsed {
            showsEmpty = false
            exitPending = false
        } else {
            exitPending = true
        }
        return false
    }

    mutating func minimumReached() {
        minimumElapsed = true
        guard exitPending else { return }
        showsEmpty = false
        exitPending = false
    }
}

/// Radarın 100–300 ms'lik ilk mDNS yanıtıyla flash'lanmasını engeller.
/// Sayfa hiç boş açılmadıysa kapı devreye girmez; içerik beklemeden gösterilir.
private struct EmptyStateGate<EmptyContent: View, Content: View>: View {
    let empty: Bool
    let minimumVisible: Duration
    @ViewBuilder let emptyContent: EmptyContent
    @ViewBuilder let content: Content

    @State private var model: EmptyStateGateModel
    @State private var episode: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        empty: Bool,
        minimumVisible: Duration = .seconds(1.8),
        @ViewBuilder emptyContent: () -> EmptyContent,
        @ViewBuilder content: () -> Content
    ) {
        self.empty = empty
        self.minimumVisible = minimumVisible
        self.emptyContent = emptyContent()
        self.content = content()
        _model = State(initialValue: EmptyStateGateModel(empty: empty))
        _episode = State(initialValue: empty ? 1 : 0)
    }

    var body: some View {
        Group {
            if model.showsEmpty {
                emptyContent
                    .transition(.opacity)
            } else {
                content
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.showsEmpty)
        .onChange(of: empty) { _, newValue in
            if model.update(empty: newValue) { episode += 1 }
        }
        .task(id: episode) {
            guard episode > 0, model.showsEmpty else { return }
            try? await Task.sleep(for: minimumVisible)
            guard !Task.isCancelled else { return }
            model.minimumReached()
        }
    }
}

// MARK: - Durum ekranları

/// Kimlik anahtar zincirinden yüklenirken. macOS izin penceresi başka bir pencerenin
/// arkasında kalabildiği için bekleme uzarsa ne yapılacağı söylenir.
private struct StartingView: View {
    @State private var slow = false
    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(L10n.s("Riflo hazırlanıyor…")).foregroundStyle(.secondary)
            if slow {
                Text(L10n.s("Cihaz kimliği anahtar zincirinden okunuyor. Bir izin penceresi açıldıysa \"Her Zaman İzin Ver\"i seçin."))
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 320)
        .task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation { slow = true }
        }
    }
}

private struct EmptyLibrary: View {
    @State private var spin = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var unit: CGFloat { sizeClass == .compact ? 0.7 : 1 }

    var body: some View {
        VStack(spacing: 28) {
            ZStack {
                ForEach(0..<3) { index in
                    Circle()
                        .stroke(Riflo.brand, lineWidth: 1.5)
                        .frame(width: (90 + CGFloat(index) * 55) * unit, height: (90 + CGFloat(index) * 55) * unit)
                        .opacity(0.5 - Double(index) * 0.14)
                }
                Circle()
                    .trim(from: 0, to: 0.22)
                    .stroke(AngularGradient(colors: [.clear, Riflo.cyan], center: .center), style: StrokeStyle(lineWidth: 60))
                    .frame(width: 140 * unit, height: 140 * unit)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .blur(radius: 6)
                    .opacity(0.5)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Riflo.brand)
                    .frame(width: 78, height: 78)
                    .glassEffect(.regular, in: .circle)
            }
            .frame(height: 210 * unit)
            .onAppear {
                if !reduceMotion {
                    withAnimation(.linear(duration: 3.5).repeatForever(autoreverses: false)) { spin = true }
                }
            }
            VStack(spacing: 8) {
                Text(L10n.s("Cihazlar aranıyor")).font(.system(.title2, design: .rounded).weight(.bold))
                Text(hint)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 440)
            }
            Group {
                if sizeClass == .compact {
                    VStack(spacing: 10) { steps }
                } else {
                    HStack(alignment: .top, spacing: 12) { steps }
                }
            }
            .frame(maxWidth: 720)
        }
        .frame(maxWidth: .infinity, minHeight: 360 * unit)
    }

    private var hint: String {
        #if os(iOS)
        L10n.s("Kontrol etmek istediğiniz bilgisayarda Riflo'yu açıp uzaktan erişimi etkinleştirin; aynı Wi-Fi'deyse burada belirir. iPhone kontrol eden taraftır — karşı cihazın listesinde iPhone görünmez.")
        #else
        L10n.s("Kontrol etmek istediğiniz bilgisayarda Riflo'yu açıp uzaktan erişimi etkinleştirin. Aynı ağdaysa burada kendiliğinden belirir.")
        #endif
    }

    @ViewBuilder private var steps: some View {
        Step(number: 1, symbol: "desktopcomputer", text: L10n.s("Bilgisayarda Riflo › Uzaktan erişimi açın"))
        Step(number: 2, symbol: "qrcode", text: L10n.s("Eşleştirme kodunu gösterin"))
        Step(number: 3, symbol: "hand.tap", text: L10n.s("Burada cihaza dokunup kodu girin"))
    }

    private struct Step: View {
        let number: Int
        let symbol: String
        let text: String
        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: symbol).font(.title3).foregroundStyle(Riflo.brand)
                    Spacer()
                    Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                }
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(minWidth: 150, maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

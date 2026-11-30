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
    @State private var connectHovered = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    private var nearbyDevices: [Device] { directory.nearbyDevices.filter(\.isOnline) }
    private var isEmpty: Bool { directory.pairedDevices.isEmpty && nearbyDevices.isEmpty }

    public var body: some View {
        let _ = appLanguage
        ZStack {
            if showsBackdrop { AmbientBackground() }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    if let banner { banner }
                    switch directory.status {
                    case .starting:
                        StartingView()
                    case .failed(let message):
                        ContentUnavailableView("\(L10n.s("Riflo başlatılamadı"))", systemImage: "exclamationmark.triangle", description: Text(message))
                    case .ready:
                        if !directory.pairedDevices.isEmpty { library }
                        nearby
                    }
                }
                .padding(.horizontal, compact ? 18 : 34)
                .padding(.top, compact ? 8 : 26)
                .padding(.bottom, 40)
                .frame(maxWidth: 1400)
                .frame(maxWidth: .infinity)
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .rifloHideScrollLine()
        }
        .preferredColorScheme(.dark)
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
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                heading
                Spacer(minLength: 0)
                if directory.status == .ready { remoteEntry.fixedSize() }
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                if directory.status == .ready { remoteEntry }
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.s("Cihazlarınız"))
                .font(.system(size: 40, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            if directory.status == .ready && !isEmpty { summaryLine }
        }
    }

    private var summaryLine: some View {
        Text(summary(pairedOnline: directory.pairedDevices.filter(\.isOnline).count))
            .font(.callout)
            .foregroundStyle(.white.opacity(0.72))
    }

    private var remoteEntry: some View {
        Button {
            connectById = true
        } label: {
            Label(L10n.s("Kimlikle bağlan"), systemImage: "qrcode.viewfinder")
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .foregroundStyle(Riflo.workspaceRail)
                .background(connectHovered ? Riflo.cyan.opacity(0.85) : Riflo.cyan, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(PressableStyle())
        .onHover { connectHovered = $0 }
        .accessibilityIdentifier("riflo-remote-entry")
    }

    private func summary(pairedOnline: Int) -> String {
        let total = directory.pairedDevices.count
        if total == 0 {
            let nearby = nearbyDevices.count
            return nearby == 1 ? L10n.s("Yakında 1 cihaz bulundu") : L10n.f("Yakında %d cihaz bulundu", nearby)
        }
        return total == 1 ? L10n.f("1 cihaz · %d çevrimiçi", pairedOnline) : L10n.f("%d cihaz · %d çevrimiçi", total, pairedOnline)
    }

    private var nearby: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.s("Yakındaki cihazlar"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Group {
                        switch directory.discoveryStatus {
                        case .starting: Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(Riflo.cyan)
                        case .browsing: ScanningPulse()
                        case .unavailable: Image(systemName: "wifi.slash").foregroundStyle(Riflo.warning)
                        }
                    }
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                    Text(discoveryTitle)
                        .font(.callout.weight(.semibold))
                        .accessibilityIdentifier("riflo-discovery-status")
                }
                if directory.discoveryStatus == .unavailable {
                    Text(L10n.s("Ağ bağlantınızı ve Riflo’nun Yerel Ağ iznini kontrol edin. Kimlikle bağlanmayı da deneyebilirsiniz."))
                        .foregroundStyle(.white.opacity(0.72))
                } else if nearbyDevices.isEmpty {
                    Text(L10n.s("Kontrol etmek istediğiniz bilgisayarda Riflo’yu açın. Uzaktan erişimi etkinleştirin ve iki cihazın aynı ağda olduğundan emin olun."))
                        .foregroundStyle(.white.opacity(0.72))
                } else {
                    nearbyResults
                }
            }
            .font(.callout)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Riflo.workspacePanelBottom, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Riflo.workspaceBorder).allowsHitTesting(false) }
        }
    }

    private var discoveryTitle: String {
        switch directory.discoveryStatus {
        case .starting: L10n.s("Yerel ağ taraması başlatılıyor…")
        case .browsing: L10n.s("Ağ taranıyor")
        case .unavailable: L10n.s("Yerel ağ taraması kullanılamıyor")
        }
    }

    private var nearbyResults: some View {
        LazyVGrid(columns: [GridItem(compact ? .flexible() : .adaptive(minimum: 220), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(nearbyDevices) { device in
                NearbyPill(device: device) { pairing = device }
            }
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
                LazyVGrid(columns: [GridItem(compact ? .flexible() : .adaptive(minimum: 270, maximum: 380), spacing: 16)], alignment: .leading, spacing: 16) {
                    deviceCards
                }
            }
        }
    }

    private var deviceCards: some View {
        ForEach(paired) { device in
            DeviceCard(device: device, session: directory.sessions[device.id], action: { open(device) }, cardMenu: { menu(for: device) })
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
                            .padding(.horizontal, 11)
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(filter == item ? .white : .secondary)
                    .glassEffect(filter == item ? .regular.tint(Riflo.accent.opacity(0.55)).interactive() : .regular.interactive(), in: .capsule)
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for device: Device) -> some View {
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

    /// Tüm filtre değişimleri aynı hareket dilinden geçer — chip ve boş-filtre
    /// sıfırlama butonu ayrı animasyon kararları taşımaz.
    private func selectFilter(_ item: Filter) {
        guard filter != item else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { filter = item }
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
    let action: () -> Void
    @ViewBuilder let cardMenu: CardMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    platformIcon
                    Spacer(minLength: 0)
                    statusLabel.font(.system(size: 13, weight: .medium))
                }
                Text(device.displayName)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
                    .padding(.top, 8)
                deviceDetail.font(.system(size: 13))
            }
            .padding(.init(top: 16, leading: 16, bottom: 12, trailing: 16))
            Rectangle().fill(Riflo.workspaceBorder).frame(height: 1)
            HStack {
                Button(action: action) {
                    Label(L10n.s("Bağlan"), systemImage: "arrow.right")
                        .font(.callout.weight(.semibold))
                        .frame(minHeight: 36, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Riflo.cyan)
                .accessibilityHint(device.displayName)
                .accessibilityIdentifier("device-\(device.id)")
                Spacer(minLength: 0)
                actions
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Riflo.workspacePanelTop, Riflo.workspacePanelBottom], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Riflo.workspaceBorder).allowsHitTesting(false) }
    }

    private var status: String {
        if session?.state == .connected && session?.hasVideo == true { return L10n.s("Etkin") }
        return L10n.s(device.isOnline ? "Çevrimiçi" : "Çevrimdışı")
    }

    private var detail: String? { device.statusText == status ? nil : device.statusText }

    private var statusLabel: some View {
        Text(status)
            .foregroundStyle(session?.state == .connected && session?.hasVideo == true ? Riflo.cyan : device.isOnline ? Riflo.online : .white.opacity(0.72))
    }

    @ViewBuilder private var deviceDetail: some View {
        if let detail {
            Text(detail).foregroundStyle(.white.opacity(0.72))
        }
    }

    private var platformIcon: some View {
        Image(systemName: device.symbol)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(Riflo.cyan)
            .frame(width: 40, height: 40)
            .background(Riflo.workspaceRaised, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    private var actions: some View {
        Menu { cardMenu } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.s("Cihaz eylemleri"))
        .accessibilityHint(device.displayName)
        .accessibilityIdentifier("device-menu-\(device.id)")
    }
}

private struct NearbyPill: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let device: Device
    let action: () -> Void

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        Button(action: action) {
            layout {
                HStack(spacing: 10) {
                    Image(systemName: device.symbol)
                        .font(.title3)
                        .frame(width: 36, height: 36)
                        .foregroundStyle(Riflo.cyan)
                        .background(Riflo.workspaceRaised, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.displayName).font(.headline).lineLimit(2)
                        Text(device.platform.label + L10n.s(" · yerel ağ"))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.s("Eşleş"))
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .foregroundStyle(Riflo.workspaceRail)
                    .background(Riflo.cyan, in: Capsule())
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(Riflo.workspaceRail, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Riflo.workspaceBorder).allowsHitTesting(false) }
            .contentShape(.rect)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ScanningPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if !reduceMotion && scenePhase == .active { Ring() }
            Circle()
                .fill(Riflo.cyan)
                .frame(width: 5, height: 5)
        }
    }

    private struct Ring: View {
        @State private var expanded = false

        var body: some View {
            Circle()
                .stroke(Riflo.cyan, lineWidth: 1)
                .scaleEffect(expanded ? 1.2 : 0.45)
                .opacity(expanded ? 0 : 0.65)
                .onAppear {
                    withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                        expanded = true
                    }
                }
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

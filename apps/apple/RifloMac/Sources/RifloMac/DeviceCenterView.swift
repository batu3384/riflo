import CoreImage
import RifloCore
import SwiftUI

private extension DiscoveredDevice {
    /// Platform ipucu isim/TXT verisinden çıkarılamadığında genel ikon —
    /// şimdilik tek istemci türleri Mac/iOS; isimde "iphone/ipad" geçerse mobil.
    var platformIcon: String {
        let lowered = name.lowercased()
        if lowered.contains("iphone") { return "iphone" }
        if lowered.contains("ipad") { return "ipad" }
        return "laptopcomputer"
    }
}

// MARK: - Ana görünüm — sidebar + içerik

struct DeviceCenterView: View {
    @Environment(AppState.self) private var appState
    #if DEBUG
    // UI test otomasyonu: -uitest-section <ad> ile başlangıç sekmesi seçilir
    @State private var selection: SidebarItem = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-uitest-section"), i + 1 < args.count,
           let item = SidebarItem(rawValue: args[i + 1]) {
            return item
        }
        return .connect
    }()
    #else
    @State private var selection: SidebarItem = .connect
    #endif

    enum SidebarItem: String, CaseIterable, Identifiable {
        case connect = "Bağlan"
        case thisMac = "Bu Mac"
        case trusted = "Güvenilen"
        case settings = "Ayarlar"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .connect: "antenna.radiowaves.left.and.right"
            case .thisMac: "laptopcomputer"
            case .trusted: "lock.shield"
            case .settings: "gearshape"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(RifloTheme.hairline).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RifloTheme.canvas)
        }
        .background(RifloTheme.canvas)
        #if DEBUG
        // UI test otomasyonu: -uitest-light light mode zorlar
        .preferredColorScheme(CommandLine.arguments.contains("-uitest-light") ? .light : nil)
        #endif
        .frame(minWidth: 680, idealWidth: 780, minHeight: 480)
        .onAppear {
            appState.startDiscoveryIfNeeded()
            appState.refreshTrustedPeers()
            appState.refreshActiveSessionCount()
            #if DEBUG
            // UI test otomasyonu: -uitest-pairing host'u açıp eşleştirme başlatır
            if CommandLine.arguments.contains("-uitest-pairing") {
                if !appState.hostEnabled { appState.toggleHost() }
                if appState.pairingPin == nil { appState.togglePairing() }
            }
            #endif
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            appState.refreshActiveSessionCount()
        }
    }

    // MARK: Sidebar — surface, hairline ritmi, tek accent gösterge

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Riflo")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(RifloTheme.textPrimary)
                .padding(.horizontal, 16)
                .padding(.top, 34)
                .padding(.bottom, 12)

            ForEach(SidebarItem.allCases) { item in
                Button {
                    selection = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 18)
                            .foregroundStyle(selection == item ? RifloTheme.accent : RifloTheme.textTertiary)
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: selection == item ? .medium : .regular))
                            .foregroundStyle(selection == item ? RifloTheme.textPrimary : RifloTheme.textSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        if selection == item {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(RifloTheme.elevated)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.rawValue)
                .padding(.horizontal, 8)
            }

            Spacer()

            // Host durumu — sidebar altı, tek satır canlı bilgi
            HStack(spacing: 7) {
                RifloTheme.StatusDot(
                    color: appState.hostEnabled ? RifloTheme.online : RifloTheme.textTertiary,
                    size: 7
                )
                Text(appState.hostEnabled ? "Paylaşım açık" : "Paylaşım kapalı")
                    .font(.system(size: 11))
                    .foregroundStyle(RifloTheme.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 180)
        .background(RifloTheme.surface)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .connect: ConnectDetail()
        case .thisMac: ThisMacDetail()
        case .trusted: TrustedDetail()
        case .settings: SettingsDetail()
        }
    }
}

// MARK: - Sayfa başlığı

private struct PageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(RifloTheme.textPrimary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(RifloTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Bölüm etiketi — uppercase caption ritmi
private struct SectionLabel: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(RifloTheme.textTertiary)
    }

    init(_ title: String) {
        self.title = title
    }
}

// MARK: - Bağlan

private struct ConnectDetail: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var remotePeerId = ""
    @FocusState private var remoteFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Bağlan", subtitle: "Ağındaki ya da uzaktaki bir cihaza eriş")

                ApprovalCard()
                ActiveSessionCard()

                HStack(alignment: .top, spacing: 12) {
                    ownIdHero
                    remoteHero
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Ağdaki Cihazlar")
                    if appState.devices.isEmpty {
                        searchingState
                    } else {
                        VStack(spacing: 8) {
                            ForEach(appState.devices) { device in
                                DeviceCard(device: device, trusted: appState.trustedPeerIds.contains(device.peerId)) {
                                    appState.connect(to: device) { peerId in
                                        openWindow(id: "session", value: peerId)
                                    }
                                } onPair: { pin, completion in
                                    appState.pair(device, pin: pin, completion: completion)
                                }
                            }
                        }
                    }
                }

            }
            .padding(28)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
    }

    /// AnyDesk-tarzı hero: bu cihazın kimliği — büyük, tek tıkla kopyalanır.
    private var ownIdHero: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel("Bu Cihazın Kimliği")
                Spacer()
                if appState.hostEnabled {
                    Circle().fill(RifloTheme.online).frame(width: 6, height: 6)
                    Text("Paylaşım açık").font(.system(size: 10)).foregroundStyle(RifloTheme.online)
                }
            }
            let peerId = appState.hostPeerId.isEmpty ? appState.clientPeerId : appState.hostPeerId
            HStack(spacing: 8) {
                Text(peerId.isEmpty ? "…" : peerId)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(RifloTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                CopyButton(text: peerId)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rifloCard()
    }

    /// AnyDesk-tarzı hero: uzak cihaza bağlan — tek input + tek buton.
    private var remoteHero: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Uzak Cihaza Bağlan")
            HStack(spacing: 8) {
                TextField("Peer kimliği", text: $remotePeerId)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(RifloTheme.textPrimary)
                    .focused($remoteFocused)
                    .onSubmit(connectRemote)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(RifloTheme.canvas)
                            .overlay {
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(
                                        remoteFocused ? RifloTheme.accent.opacity(0.6) : RifloTheme.hairline,
                                        lineWidth: 1
                                    )
                            }
                    }
                Button("Bağlan", action: connectRemote)
                    .buttonStyle(RifloTheme.PrimaryButtonStyle(
                        enabled: remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count >= 32
                    ))
                    .disabled(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rifloCard()
    }

    private var searchingState: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Yerel ağda cihaz aranıyor…")
                .font(.system(size: 12.5))
                .foregroundStyle(RifloTheme.textSecondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .rifloCard()
    }

    private func connectRemote() {
        appState.connectRemote(peerId: remotePeerId) { peerId in
            openWindow(id: "session", value: peerId)
        }
        remotePeerId = ""
    }
}

// MARK: - Cihaz kartı — bilgi hiyerarşisi: ikon, isim, durum, aksiyon

private struct DeviceCard: View {
    let device: DiscoveredDevice
    let trusted: Bool
    let onConnect: () -> Void
    let onPair: (String, @MainActor @escaping (Bool) -> Void) -> Void

    @State private var showPinSheet = false
    @State private var hovering = false
    @State private var pinInput = ""
    @State private var pairing = false
    @State private var pinRejected = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                RifloTheme.IconTile(systemName: device.platformIcon, size: 40)
                RifloTheme.StatusDot(size: 8)
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(device.name.isEmpty ? "İsimsiz cihaz" : device.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(RifloTheme.textPrimary)
                    if trusted {
                        Text("Güvenilen")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(RifloTheme.online)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(RifloTheme.online.opacity(0.12), in: Capsule())
                    }
                }
                Text(device.ip)
                    .font(.system(size: 11.5))
                    .foregroundStyle(RifloTheme.textTertiary)
                    .accessibilityIdentifier("riflo-device-ip")
            }

            Spacer()

            Button {
                if trusted {
                    onConnect()
                } else {
                    pinInput = ""
                    pinRejected = false
                    showPinSheet = true
                }
            } label: {
                Text(trusted ? "Bağlan" : "Eşleştir ve Bağlan")
            }
            .buttonStyle(RifloTheme.PrimaryButtonStyle())
            .accessibilityIdentifier("riflo-device-connect")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .rifloCard(hovering: hovering)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("riflo-device-\(device.peerId)")
        .sheet(isPresented: $showPinSheet) {
            PinEntrySheet(
                deviceName: device.name,
                pin: $pinInput,
                pairing: pairing,
                rejected: pinRejected,
                onSubmit: submitPin,
                onCancel: { showPinSheet = false }
            )
        }
    }

    private func submitPin() {
        pairing = true
        pinRejected = false
        onPair(pinInput) { success in
            pairing = false
            if success {
                showPinSheet = false
                onConnect()
            } else {
                pinRejected = true
            }
        }
    }
}

// MARK: - PIN giriş sheet'i — key-cap digit kutuları

private struct PinEntrySheet: View {
    let deviceName: String
    @Binding var pin: String
    let pairing: Bool
    let rejected: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 5) {
                Text("\(deviceName) ile eşleştir")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RifloTheme.textPrimary)
                Text("Karşı cihazın ekranındaki 6 haneli PIN'i gir")
                    .font(.system(size: 12))
                    .foregroundStyle(RifloTheme.textSecondary)
            }
            .padding(.top, 4)

            // Key-cap digit kutuları — girilen haneler belirir, aktif kutu accent kenarlıklı
            HStack(spacing: 7) {
                ForEach(0..<6, id: \.self) { index in
                    ZStack {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(RifloTheme.card)
                            .overlay {
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(
                                        index == pin.count ? RifloTheme.accent.opacity(0.7) : RifloTheme.hairlineStrong,
                                        lineWidth: 1
                                    )
                            }
                            .frame(width: 34, height: 42)
                        if index < pin.count {
                            Text(String(pin[pin.index(pin.startIndex, offsetBy: index)]))
                                .font(.system(size: 19, weight: .semibold, design: .monospaced))
                                .foregroundStyle(RifloTheme.textPrimary)
                        }
                    }
                }
            }

            // gizli gerçek alan — klavye girdisi buraya akar
            TextField("", text: $pin)
                .font(.system(size: 1))
                .foregroundStyle(.clear)
                .textFieldStyle(.plain)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .accessibilityIdentifier("riflo-pin-field")
                .onSubmit(onSubmit)
                .onChange(of: pin) { _, newValue in
                    let digits = newValue.filter(\.isNumber)
                    if digits != newValue || digits.count > 6 {
                        pin = String(digits.prefix(6))
                    }
                }

            if rejected {
                Label("PIN reddedildi — yeniden dene", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(RifloTheme.danger)
                    .accessibilityIdentifier("riflo-pin-rejected")
            }

            HStack(spacing: 10) {
                Button("Vazgeç", action: onCancel)
                    .buttonStyle(RifloTheme.SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button {
                    onSubmit()
                } label: {
                    Group {
                        if pairing {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Eşleştir")
                        }
                    }
                    .frame(minWidth: 56)
                }
                .buttonStyle(RifloTheme.PrimaryButtonStyle(enabled: pin.count == 6 && !pairing))
                .keyboardShortcut(.defaultAction)
                .disabled(pin.count != 6 || pairing)
                .accessibilityIdentifier("riflo-pin-submit")
            }
        }
        .padding(24)
        .frame(width: 320)
    }
}

// MARK: - Durum kartları — semantik renk yalnızca burada

private struct ActiveSessionCard: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.activeHostSessionCount > 0 {
            HStack(spacing: 11) {
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.system(size: 15))
                    .foregroundStyle(RifloTheme.danger)
                VStack(alignment: .leading, spacing: 1) {
                    Text(appState.activeHostSessionCount == 1 ? "Uzak oturum aktif" : "\(appState.activeHostSessionCount) uzak oturum aktif")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(RifloTheme.textPrimary)
                    Text("Birisi şu anda bu Mac'i izliyor")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RifloTheme.textSecondary)
                }
                Spacer()
                Button("Tümünü Kes") {
                    appState.terminateAllSessions()
                }
                .buttonStyle(RifloTheme.SecondaryButtonStyle())
                .foregroundStyle(RifloTheme.danger)
                .accessibilityIdentifier("riflo-terminate-all")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(RifloTheme.danger.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(RifloTheme.danger.opacity(0.25), lineWidth: 1)
                    }
            }
        }
    }
}

private struct ApprovalCard: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let pending = appState.pendingApproval {
            HStack(spacing: 11) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 15))
                    .foregroundStyle(RifloTheme.warning)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Bağlantı isteği")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(RifloTheme.textPrimary)
                    Text("\(pending.peerName) bu Mac'e bağlanmak istiyor")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RifloTheme.textSecondary)
                }
                Spacer()
                Button("Reddet") { appState.resolveApproval(approved: false) }
                    .buttonStyle(RifloTheme.SecondaryButtonStyle())
                Button("İzin Ver") { appState.resolveApproval(approved: true) }
                    .buttonStyle(RifloTheme.PrimaryButtonStyle())
                    .accessibilityIdentifier("riflo-approval-allow")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(RifloTheme.warning.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(RifloTheme.warning.opacity(0.25), lineWidth: 1)
                    }
            }
        }
    }
}

// MARK: - Bu Mac

private struct ThisMacDetail: View {
    @Environment(AppState.self) private var appState
    @State private var peerIdCopied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Bu Mac", subtitle: "Ekran paylaşımı ve cihaz eşleştirme")

                ActiveSessionCard()
                ApprovalCard()

                // Paylaşım anahtarı
                HStack(spacing: 12) {
                    RifloTheme.IconTile(
                        systemName: "display",
                        size: 38,
                        tint: appState.hostEnabled ? RifloTheme.accent : RifloTheme.textTertiary
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Ekran Paylaşımı")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(RifloTheme.textPrimary)
                        Text(appState.hostEnabled
                             ? "Güvenilen cihazlar bu Mac'e bağlanabilir"
                             : "Açıldığında güvenilen cihazlar erişebilir")
                            .font(.system(size: 11.5))
                            .foregroundStyle(RifloTheme.textSecondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { appState.hostEnabled },
                        set: { _ in appState.toggleHost() }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(RifloTheme.accent)
                    .accessibilityIdentifier("riflo-host-toggle")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .rifloCard()

                if let error = appState.hostError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RifloTheme.danger)
                        .lineLimit(3)
                }

                // Eşleştirme
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Yeni Cihaz Eşleştir")
                    if let pin = appState.pairingPin {
                        pairingActive(pin: pin)
                    } else {
                        pairingIdle
                    }
                }

                // Kimlik
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Bu Mac'in Kimliği")
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Uzak ağdan bağlanmak isteyenler bu kimliği kullanır")
                            .font(.system(size: 12.5))
                            .foregroundStyle(RifloTheme.textSecondary)
                        HStack(spacing: 8) {
                            Text(appState.hostPeerId.isEmpty ? "—" : appState.hostPeerId)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(RifloTheme.textPrimary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                                .background {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(RifloTheme.canvas)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 7)
                                                .strokeBorder(RifloTheme.hairline, lineWidth: 1)
                                        }
                                }
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(appState.hostPeerId, forType: .string)
                                peerIdCopied = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    peerIdCopied = false
                                }
                            } label: {
                                Image(systemName: peerIdCopied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 12))
                                    .foregroundStyle(peerIdCopied ? RifloTheme.online : RifloTheme.textPrimary)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .buttonStyle(RifloTheme.SecondaryButtonStyle())
                            .help("Kopyala")
                            .disabled(appState.hostPeerId.isEmpty)
                        }
                    }
                    .padding(14)
                    .rifloCard()
                }
            }
            .padding(28)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
    }

    // Eşleştirme aktif — QR + key-cap PIN; bilgi kendisi görsel, dekorasyona gerek yok
    private func pairingActive(pin: String) -> some View {
        HStack(alignment: .center, spacing: 22) {
            if let payload = appState.pairingQrPayload, let qr = Self.qrImage(from: payload) {
                Image(nsImage: qr)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 124, height: 124)
                    .padding(9)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                    }
                    .accessibilityIdentifier("riflo-pairing-qr")
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("iOS uygulamasıyla QR'ı tara ya da PIN'i gir")
                    .font(.system(size: 12.5))
                    .foregroundStyle(RifloTheme.textSecondary)

                HStack(spacing: 6) {
                    ForEach(0..<6, id: \.self) { index in
                        Text(String(pin[pin.index(pin.startIndex, offsetBy: index)]))
                            .font(.system(size: 20, weight: .semibold, design: .monospaced))
                            .foregroundStyle(RifloTheme.textPrimary)
                            .frame(width: 32, height: 40)
                            .background {
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(RifloTheme.canvas)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 7)
                                            .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                                    }
                            }
                    }
                }
                .accessibilityIdentifier("riflo-pin-display")

                HStack(spacing: 12) {
                    Text("2 dakika geçerli · tek kullanımlık")
                        .font(.system(size: 11))
                        .foregroundStyle(RifloTheme.textTertiary)
                    Button("İptal Et") {
                        appState.togglePairing()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(RifloTheme.accent)
                    .buttonStyle(.plain)
                }
            }
            Spacer()
        }
        .padding(16)
        .rifloCard()
    }

    private var pairingIdle: some View {
        HStack(spacing: 12) {
            RifloTheme.IconTile(systemName: "qrcode", size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text("QR ya da PIN ile güvenli eşleştirme")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(RifloTheme.textPrimary)
                if !appState.hostEnabled {
                    Text("Eşleştirme için önce ekran paylaşımını aç")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RifloTheme.warning)
                } else {
                    Text("Yeni bir cihazın bu Mac'e erişmesine izin ver")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RifloTheme.textSecondary)
                }
            }
            Spacer()
            Button("Eşleştirme Başlat") {
                appState.togglePairing()
            }
            .buttonStyle(RifloTheme.PrimaryButtonStyle(enabled: appState.hostEnabled))
            .disabled(!appState.hostEnabled)
            .accessibilityIdentifier("riflo-start-pairing")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .rifloCard()
    }

    private static func qrImage(from payload: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - Güvenilen cihazlar

private struct TrustedDetail: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Güvenilen Cihazlar", subtitle: "Bu Mac'e bağlanma yetkisi olan cihazlar")

                if appState.trustedPeers.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 8) {
                        ForEach(appState.trustedPeers) { peer in
                            trustedRow(peer)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .onAppear { appState.refreshTrustedPeers() }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(RifloTheme.card)
                    .overlay(Circle().strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1))
                    .frame(width: 52, height: 52)
                Image(systemName: "lock.shield")
                    .font(.system(size: 20))
                    .foregroundStyle(RifloTheme.textTertiary)
            }
            Text("Henüz güvenilen cihaz yok")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(RifloTheme.textPrimary)
            Text("Bir cihazla eşleştirme yaptığında burada listelenir")
                .font(.system(size: 12))
                .foregroundStyle(RifloTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    private func trustedRow(_ peer: TrustedPeer) -> some View {
        HStack(spacing: 12) {
            RifloTheme.IconTile(systemName: "checkmark.shield", size: 38, tint: RifloTheme.online)
            VStack(alignment: .leading, spacing: 1) {
                Text(peer.name.isEmpty ? "İsimsiz cihaz" : peer.name)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(RifloTheme.textPrimary)
                HStack(spacing: 8) {
                    Text(String(peer.id.prefix(16)) + "…")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(RifloTheme.textTertiary)
                    if let lastUsed = peer.lastUsed {
                        Text("· " + lastUsed.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10.5))
                            .foregroundStyle(RifloTheme.textTertiary)
                    }
                }
            }
            Spacer()
            if RifloHostHandle.cachedWolMac(peerId: peer.id) != nil {
                Button {
                    appState.wakeDevice(peerId: peer.id)
                } label: {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 11))
                }
                .buttonStyle(RifloTheme.SecondaryButtonStyle())
                .help("Wake-on-LAN ile uyandır")
            }
            Button {
                appState.revokeTrustedPeer(peer.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(RifloTheme.SecondaryButtonStyle())
            .help("Erişimi kaldır")
            .accessibilityIdentifier("riflo-revoke-\(peer.id.prefix(8))")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .rifloCard()
    }
}

// MARK: - Ayarlar — gruplu kart satırları

private struct SettingsDetail: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Ayarlar", subtitle: "Güvenlik ve ağ davranışı")

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Güvenlik")
                    VStack(spacing: 0) {
                        settingsRow(
                            title: "Her bağlantıda onay iste",
                            subtitle: "Güvenilen cihazlar bile her bağlantıda onay bekler",
                            isOn: Binding(
                                get: { appState.requireApproval },
                                set: { _ in appState.toggleRequireApproval() }
                            )
                        )
                        rowDivider
                        settingsRow(
                            title: "Son oturum bitince ekranı kilitle",
                            subtitle: "Uzak oturum kapandığında Mac otomatik kilitlenir",
                            isOn: Binding(
                                get: { appState.lockOnSessionEnd },
                                set: { _ in appState.toggleLockOnSessionEnd() }
                            )
                        )
                    }
                    .rifloCard()
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Ağ")
                    VStack(spacing: 0) {
                        settingsRow(
                            title: "Yalnızca yerel ağ",
                            subtitle: "İnternet üzerinden bağlantı kurulamaz; yalnızca LAN",
                            isOn: Binding(
                                get: { appState.lanOnly },
                                set: { _ in appState.toggleLanOnly() }
                            )
                        )
                    }
                    .rifloCard()
                }
            }
            .padding(28)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(RifloTheme.hairline)
            .frame(height: 1)
            .padding(.leading, 14)
    }

    private func settingsRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(RifloTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(RifloTheme.textSecondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(RifloTheme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}


/// Tek-tık kopyala butonu — checkmark geri bildirimli micro-interaction.
private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(copied ? RifloTheme.online : RifloTheme.textSecondary)
                .frame(width: 26, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(RifloTheme.elevated)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(RifloTheme.hairline, lineWidth: 1)
                        }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Kopyala")
        .accessibilityLabel("Kimliği kopyala")
    }
}

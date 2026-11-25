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

// MARK: - Ana görünüm — custom sidebar + aurora detail

struct DeviceCenterView: View {
    @Environment(AppState.self) private var appState
    @State private var selection: SidebarItem = .connect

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
            Divider().opacity(0.3)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RifloTheme.AuroraBackground())
        }
        .frame(minWidth: 680, idealWidth: 760, minHeight: 480)
        .onAppear {
            appState.startDiscoveryIfNeeded()
            appState.refreshTrustedPeers()
            appState.refreshActiveSessionCount()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            appState.refreshActiveSessionCount()
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Brand
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(RifloTheme.accentGradient)
                        .frame(width: 32, height: 32)
                        .shadow(color: RifloTheme.accent.opacity(0.5), radius: 6)
                    Image(systemName: "display")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text("Riflo")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 18)

            ForEach(SidebarItem.allCases) { item in
                Button {
                    selection = item
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 20)
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: selection == item ? .semibold : .regular))
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .foregroundStyle(selection == item ? .white : .primary)
                    .background {
                        if selection == item {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(RifloTheme.accentGradient)
                                .shadow(color: RifloTheme.accent.opacity(0.4), radius: 5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
            }

            Spacer()

            // Host durum özeti — sidebar altında canlılık işareti
            HStack(spacing: 8) {
                if appState.hostEnabled {
                    RifloTheme.OnlineDot(size: 8)
                    Text("Paylaşım açık")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Circle()
                        .fill(.secondary.opacity(0.5))
                        .frame(width: 8, height: 8)
                    Text("Paylaşım kapalı")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .frame(width: 188)
        .background(.ultraThinMaterial)
    }

    // MARK: Detail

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
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 24, weight: .bold, design: .rounded))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Bağlan — LAN cihazları + uzak bağlantı

private struct ConnectDetail: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var remotePeerId = ""
    @FocusState private var remoteFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Bağlan", subtitle: "Ağındaki ya da uzaktaki bir cihaza eriş")

                ApprovalCard()
                ActiveSessionCard()

                // LAN cihazları
                VStack(alignment: .leading, spacing: 12) {
                    Label("Ağdaki Cihazlar", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
                    if appState.devices.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Cihaz aranıyor…")
                                    .font(.callout.weight(.medium))
                                Text("Aynı ağda Riflo açık bir Mac ya da telefon otomatik belirir")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(16)
                        .rifloGlass()
                    } else {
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

                // WAN uzak bağlantı
                VStack(alignment: .leading, spacing: 12) {
                    Label("Uzak Cihaz", systemImage: "globe")
                        .font(.headline)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Farklı ağdaki bir cihaza peer kimliğiyle bağlan")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Image(systemName: "key.fill")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                            TextField("Peer kimliği", text: $remotePeerId)
                                .textFieldStyle(.plain)
                                .font(.system(.callout, design: .monospaced))
                                .focused($remoteFocused)
                                .onSubmit(connectRemote)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background {
                            RoundedRectangle(cornerRadius: 9)
                                .fill(.black.opacity(0.18))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                                }
                        }
                        HStack {
                            Spacer()
                            Button(action: connectRemote) {
                                Label("Bağlan", systemImage: "arrow.right.circle.fill")
                                    .font(.callout.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white)
                            .background {
                                Capsule().fill(RifloTheme.accentGradient)
                                    .shadow(color: RifloTheme.accent.opacity(0.45), radius: 6)
                            }
                            .disabled(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
                            .opacity(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32 ? 0.5 : 1)
                        }
                    }
                    .padding(14)
                    .rifloGlass()
                }
            }
            .padding(26)
        }
    }

    private func connectRemote() {
        appState.connectRemote(peerId: remotePeerId) { peerId in
            openWindow(id: "session", value: peerId)
        }
        remotePeerId = ""
    }
}

// MARK: - Cihaz kartı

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
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(RifloTheme.iconTileGradient(for: device.platformIcon))
                    .frame(width: 48, height: 48)
                    .shadow(color: RifloTheme.accent.opacity(0.35), radius: 6)
                Image(systemName: device.platformIcon)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white)
            }
            .overlay(alignment: .bottomTrailing) {
                RifloTheme.OnlineDot()
                    .offset(x: 3, y: 3)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(device.name.isEmpty ? "İsimsiz cihaz" : device.name)
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 8) {
                    Text(device.ip)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if trusted {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 8))
                            Text("Güvenilen")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(RifloTheme.online)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RifloTheme.online.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(RifloTheme.online.opacity(0.3), lineWidth: 0.5))
                    }
                }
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
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background {
                Capsule().fill(RifloTheme.accentGradient)
                    .shadow(color: RifloTheme.accent.opacity(0.45), radius: 6)
            }
            .accessibilityIdentifier("riflo-device-connect")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .rifloGlass()
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(RifloTheme.accent.opacity(hovering ? 0.45 : 0), lineWidth: 1.5)
        }
        .scaleEffect(hovering ? 1.012 : 1)
        .shadow(color: RifloTheme.accent.opacity(hovering ? 0.18 : 0), radius: 14)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: hovering)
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

// MARK: - PIN giriş sheet'i — digit-box görsel dili

private struct PinEntrySheet: View {
    let deviceName: String
    @Binding var pin: String
    let pairing: Bool
    let rejected: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(RifloTheme.accentGradient)
                    .frame(width: 54, height: 54)
                    .shadow(color: RifloTheme.accent.opacity(0.5), radius: 10)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
            }
            .padding(.top, 6)

            VStack(spacing: 4) {
                Text("\(deviceName) ile eşleştir")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                Text("Karşı cihazın ekranındaki 6 haneli PIN'i gir")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            // Görsel digit-box göstergesi — girilen haneler kutularda belirir
            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { index in
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(.black.opacity(0.22))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(
                                        index < pin.count ? RifloTheme.accent.opacity(0.8) : Color.white.opacity(0.12),
                                        lineWidth: 1.5
                                    )
                            }
                            .frame(width: 34, height: 44)
                        if index < pin.count {
                            Text(String(pin[pin.index(pin.startIndex, offsetBy: index)]))
                                .font(.system(size: 20, weight: .bold, design: .monospaced))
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
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("riflo-pin-rejected")
            }

            HStack(spacing: 12) {
                Button("Vazgeç", action: onCancel)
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
                    .font(.callout.weight(.semibold))
                    .frame(width: 70, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .background {
                    Capsule().fill(RifloTheme.accentGradient)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(pin.count != 6 || pairing)
                .opacity(pin.count != 6 ? 0.5 : 1)
                .accessibilityIdentifier("riflo-pin-submit")
            }
        }
        .padding(26)
        .frame(width: 340)
    }
}

// MARK: - Aktif oturum / onay kartları

private struct ActiveSessionCard: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.activeHostSessionCount > 0 {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.red.opacity(0.18))
                        .frame(width: 38, height: 38)
                    Image(systemName: "display.trianglebadge.exclamationmark")
                        .font(.system(size: 15))
                        .foregroundStyle(.red)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(appState.activeHostSessionCount == 1 ? "Uzak oturum aktif" : "\(appState.activeHostSessionCount) uzak oturum aktif")
                        .font(.callout.weight(.semibold))
                    Text("Birisi şu anda bu Mac'i izliyor")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Tümünü Kes", role: .destructive) {
                    appState.terminateAllSessions()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("riflo-terminate-all")
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.red.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color.red.opacity(0.35), lineWidth: 1)
                    }
            }
        }
    }
}

private struct ApprovalCard: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let pending = appState.pendingApproval {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(RifloTheme.cta.opacity(0.18))
                        .frame(width: 38, height: 38)
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .font(.system(size: 15))
                        .foregroundStyle(RifloTheme.cta)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bağlantı isteği")
                        .font(.callout.weight(.semibold))
                    Text("\(pending.peerName) bu Mac'e bağlanmak istiyor")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reddet") { appState.resolveApproval(approved: false) }
                    .buttonStyle(.bordered)
                Button("İzin Ver") { appState.resolveApproval(approved: true) }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .accessibilityIdentifier("riflo-approval-allow")
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(RifloTheme.cta.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(RifloTheme.cta.opacity(0.35), lineWidth: 1)
                    }
            }
        }
    }
}

// MARK: - Bu Mac — host paylaşımı + pairing

private struct ThisMacDetail: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Bu Mac", subtitle: "Ekran paylaşımı ve cihaz eşleştirme")

                ActiveSessionCard()
                ApprovalCard()

                // Paylaşım anahtarı
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11)
                            .fill(appState.hostEnabled ? RifloTheme.accentGradient : LinearGradient(colors: [.gray.opacity(0.4)], startPoint: .top, endPoint: .bottom))
                            .frame(width: 42, height: 42)
                        Image(systemName: "display")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ekran Paylaşımı")
                            .font(.system(size: 15, weight: .semibold))
                        Text(appState.hostEnabled
                             ? "Güvenilen cihazlar bu Mac'e bağlanabilir"
                             : "Açıldığında güvenilen cihazlar bu Mac'e erişebilir")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                .padding(16)
                .rifloGlass()

                if let error = appState.hostError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }

                // Eşleştirme — hero panel
                if let pin = appState.pairingPin {
                    pairingHero(pin: pin)
                } else {
                    pairingIdle
                }

                // Kimlik
                VStack(alignment: .leading, spacing: 10) {
                    Label("Bu Mac'in Kimliği", systemImage: "person.text.rectangle")
                        .font(.headline)
                    Text("Uzak ağdan bağlanmak isteyenler bu kimliği kullanır")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(appState.hostPeerId.isEmpty ? "—" : appState.hostPeerId)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(.black.opacity(0.18))
                            }
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(appState.hostPeerId, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.callout)
                                .padding(8)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(RifloTheme.accent)
                        .background {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(RifloTheme.accent.opacity(0.14))
                        }
                        .help("Kopyala")
                        .disabled(appState.hostPeerId.isEmpty)
                    }
                }
                .padding(16)
                .rifloGlass()
            }
            .padding(26)
        }
    }

    // Eşleştirme aktif — QR + digit-box PIN hero paneli
    private func pairingHero(pin: String) -> some View {
        HStack(alignment: .center, spacing: 24) {
            if let payload = appState.pairingQrPayload, let qr = Self.qrImage(from: payload) {
                Image(nsImage: qr)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 132, height: 132)
                    .padding(10)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: RifloTheme.cyan.opacity(0.35), radius: 12)
                    .accessibilityIdentifier("riflo-pairing-qr")
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("iOS uygulamasıyla QR'ı tara")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                Text("ya da PIN'i gir")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))

                // digit-box PIN — her hane glass kutuda
                HStack(spacing: 6) {
                    ForEach(0..<6, id: \.self) { index in
                        Text(String(pin[pin.index(pin.startIndex, offsetBy: index)]))
                            .font(.system(size: 24, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 44)
                            .background {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(.white.opacity(0.12))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 9)
                                            .strokeBorder(.white.opacity(0.3), lineWidth: 1)
                                    }
                            }
                    }
                }
                .accessibilityIdentifier("riflo-pin-display")

                Text("2 dakika geçerli · tek kullanımlık")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                Button("İptal Et") {
                    appState.togglePairing()
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background {
                    Capsule().fill(.white.opacity(0.14))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                }
            }
            Spacer()
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(LinearGradient(
                    colors: [
                        Color(red: 0.043, green: 0.380, blue: 0.361),
                        Color(red: 0.024, green: 0.235, blue: 0.271),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(
                            LinearGradient(
                                colors: [RifloTheme.cyan.opacity(0.5), RifloTheme.accent.opacity(0.15)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                }
        }
        .shadow(color: RifloTheme.accent.opacity(0.25), radius: 18, y: 6)
    }

    // Eşleştirme kapalı — davet kartı
    private var pairingIdle: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(RifloTheme.cta.opacity(0.16))
                    .frame(width: 42, height: 42)
                Image(systemName: "qrcode")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(RifloTheme.cta)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Yeni Cihaz Eşleştir")
                    .font(.system(size: 15, weight: .semibold))
                Text(appState.hostEnabled
                     ? "QR ya da PIN ile güvenli eşleştirme başlat"
                     : "Eşleştirme için önce ekran paylaşımını aç")
                    .font(.caption)
                    .foregroundStyle(appState.hostEnabled ? .secondary : RifloTheme.cta)
            }
            Spacer()
            Button {
                appState.togglePairing()
            } label: {
                Text("Eşleştirme Başlat")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background {
                Capsule().fill(LinearGradient(
                    colors: [RifloTheme.cta, Color(red: 0.918, green: 0.345, blue: 0.047)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .shadow(color: RifloTheme.cta.opacity(0.45), radius: 6)
            }
            .disabled(!appState.hostEnabled)
            .opacity(appState.hostEnabled ? 1 : 0.5)
            .accessibilityIdentifier("riflo-start-pairing")
        }
        .padding(16)
        .rifloGlass()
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
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Güvenilen Cihazlar", subtitle: "Bu Mac'e bağlanma yetkisi olan cihazlar")

                if appState.trustedPeers.isEmpty {
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(RifloTheme.accent.opacity(0.12))
                                .frame(width: 64, height: 64)
                            Image(systemName: "lock.shield")
                                .font(.system(size: 26))
                                .foregroundStyle(RifloTheme.accent)
                        }
                        VStack(spacing: 4) {
                            Text("Henüz güvenilen cihaz yok")
                                .font(.callout.weight(.semibold))
                            Text("Bir cihazla eşleştirme yaptığında burada listelenir")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                    .rifloGlass()
                } else {
                    Text("Erişimi istediğin zaman kaldırabilirsin — kaldırılan cihaz anında bağlantısı kesilir")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(appState.trustedPeers) { peer in
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(RifloTheme.online.opacity(0.14))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(RifloTheme.online)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.name.isEmpty ? "İsimsiz cihaz" : peer.name)
                                    .font(.system(size: 14, weight: .semibold))
                                Text(String(peer.id.prefix(20)) + "…")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if let lastUsed = peer.lastUsed {
                                    Text("Son kullanım: " + lastUsed.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            if RifloHostHandle.cachedWolMac(peerId: peer.id) != nil {
                                Button {
                                    appState.wakeDevice(peerId: peer.id)
                                } label: {
                                    Image(systemName: "bolt.fill")
                                        .font(.callout)
                                        .foregroundStyle(RifloTheme.cta)
                                        .padding(8)
                                        .background {
                                            Circle().fill(RifloTheme.cta.opacity(0.14))
                                        }
                                }
                                .buttonStyle(.plain)
                                .help("Wake-on-LAN ile uyandır")
                            }
                            Button(role: .destructive) {
                                appState.revokeTrustedPeer(peer.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.red.opacity(0.9))
                                    .padding(8)
                                    .background {
                                        Circle().fill(Color.red.opacity(0.12))
                                    }
                            }
                            .buttonStyle(.plain)
                            .help("Erişimi kaldır")
                            .accessibilityIdentifier("riflo-revoke-\(peer.id.prefix(8))")
                        }
                        .padding(14)
                        .rifloGlass()
                    }
                }
            }
            .padding(26)
        }
        .onAppear { appState.refreshTrustedPeers() }
    }
}

// MARK: - Ayarlar

private struct SettingsDetail: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Ayarlar", subtitle: "Güvenlik ve ağ davranışı")

                VStack(alignment: .leading, spacing: 4) {
                    Text("GÜVENLİK")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    VStack(spacing: 0) {
                        settingsRow(
                            icon: "checkmark.bubble", color: RifloTheme.cta,
                            title: "Her bağlantıda onay iste",
                            subtitle: "Güvenilen cihazlar bile her bağlantıda onay bekler",
                            isOn: Binding(
                                get: { appState.requireApproval },
                                set: { _ in appState.toggleRequireApproval() }
                            )
                        )
                        Divider().opacity(0.15).padding(.leading, 52)
                        settingsRow(
                            icon: "lock.display", color: RifloTheme.accent,
                            title: "Son oturum bitince ekranı kilitle",
                            subtitle: "Uzak oturum kapandığında Mac otomatik kilitlenir",
                            isOn: Binding(
                                get: { appState.lockOnSessionEnd },
                                set: { _ in appState.toggleLockOnSessionEnd() }
                            )
                        )
                    }
                    .rifloGlass()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("AĞ")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    VStack(spacing: 0) {
                        settingsRow(
                            icon: "network", color: Color(red: 0.478, green: 0.545, blue: 0.976),
                            title: "Yalnızca yerel ağ",
                            subtitle: "İnternet üzerinden bağlantı kurulamaz; yalnızca LAN",
                            isOn: Binding(
                                get: { appState.lanOnly },
                                set: { _ in appState.toggleLanOnly() }
                            )
                        )
                    }
                    .rifloGlass()
                }
            }
            .padding(26)
        }
    }

    private func settingsRow(icon: String, color: Color, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill(color.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(RifloTheme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

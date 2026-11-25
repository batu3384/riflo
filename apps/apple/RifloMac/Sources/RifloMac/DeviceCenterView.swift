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

// MARK: - Ana görünüm — NavigationSplitView (System Settings tarzı)

struct DeviceCenterView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var selection: SidebarItem? = .connect

    enum SidebarItem: String, CaseIterable, Identifiable {
        case connect = "Bağlan"
        case thisMac = "Bu Mac"
        case trusted = "Güvenilen Cihazlar"
        case settings = "Ayarlar"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .connect: "network"
            case .thisMac: "laptopcomputer"
            case .trusted: "lock.shield"
            case .settings: "gearshape"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(SidebarItem.allCases) { item in
                    Label(item.rawValue, systemImage: item.icon)
                        .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 185)
            .tint(RifloTheme.accent)
        } detail: {
            Group {
                switch selection {
                case .connect, nil: ConnectDetail()
                case .thisMac: ThisMacDetail()
                case .trusted: TrustedDetail()
                case .settings: SettingsDetail()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 620, idealWidth: 700, minHeight: 420)
        .onAppear {
            appState.startDiscoveryIfNeeded()
            appState.refreshTrustedPeers()
            appState.refreshActiveSessionCount()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            appState.refreshActiveSessionCount()
        }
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
            VStack(alignment: .leading, spacing: 20) {
                ApprovalCard()
                ActiveSessionCard()

                // LAN cihazları
                VStack(alignment: .leading, spacing: 10) {
                    Label("Ağdaki Cihazlar", systemImage: "network")
                        .font(.headline)
                    if appState.devices.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Yerel ağda Riflo cihazları aranıyor…")
                                .foregroundStyle(.secondary)
                                .font(.callout)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(RifloTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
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
                VStack(alignment: .leading, spacing: 10) {
                    Label("Uzak Cihaz", systemImage: "globe")
                        .font(.headline)
                    Text("Farklı ağdaki bir cihaza peer kimliğiyle bağlan")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("Peer kimliği", text: $remotePeerId)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                            .focused($remoteFocused)
                            .onSubmit(connectRemote)
                        Button("Bağlan", action: connectRemote)
                            .buttonStyle(.borderedProminent)
                            .disabled(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("Bağlan")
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
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(RifloTheme.iconTileGradient(for: device.platformIcon))
                    .frame(width: 42, height: 42)
                Image(systemName: device.platformIcon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
            }
            .overlay(alignment: .bottomTrailing) {
                // çevrimiçi — discovery'de görünen cihaz ağda canlı
                Circle()
                    .fill(RifloTheme.online)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .offset(x: 2, y: 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name.isEmpty ? "İsimsiz cihaz" : device.name)
                    .font(.body.weight(.semibold))
                HStack(spacing: 6) {
                    Text(device.ip)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if trusted {
                        Text("Güvenilen")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RifloTheme.online)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(RifloTheme.online.opacity(0.12), in: Capsule())
                    }
                }
                .accessibilityIdentifier("riflo-device-ip")
            }
            Spacer()
            Button(trusted ? "Bağlan" : "Eşleştir ve Bağlan") {
                if trusted {
                    onConnect()
                } else {
                    pinInput = ""
                    pinRejected = false
                    showPinSheet = true
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(RifloTheme.accent)
            .controlSize(.regular)
            .accessibilityIdentifier("riflo-device-connect")
        }
        .padding(12)
        .background(RifloTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06)))
        .shadow(color: .black.opacity(hovering ? 0.12 : 0.05), radius: hovering ? 8 : 3, y: hovering ? 3 : 1)
        .scaleEffect(hovering ? 1.01 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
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

// MARK: - PIN giriş sheet'i

private struct PinEntrySheet: View {
    let deviceName: String
    @Binding var pin: String
    let pairing: Bool
    let rejected: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 32))
                .foregroundStyle(.tint)
            Text("\(deviceName) ile eşleştir")
                .font(.headline)
            Text("Karşı cihazın ekranındaki 6 haneli PIN'i gir")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("000000", text: $pin)
                .font(.system(size: 24, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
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
                    if pairing {
                        ProgressView().controlSize(.small).frame(width: 60)
                    } else {
                        Text("Eşleştir").frame(width: 60)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(pin.count != 6 || pairing)
                .accessibilityIdentifier("riflo-pin-submit")
            }
        }
        .padding(24)
        .frame(width: 320)
    }
}

// MARK: - Aktif oturum / onay kartları

private struct ActiveSessionCard: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.activeHostSessionCount > 0 {
            HStack(spacing: 12) {
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(.red)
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
            .padding(12)
            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.red.opacity(0.3)))
        }
    }
}

private struct ApprovalCard: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let pending = appState.pendingApproval {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.title2)
                    .foregroundStyle(.orange)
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
            .padding(12)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.3)))
        }
    }
}

// MARK: - Bu Mac — host paylaşımı + pairing

private struct ThisMacDetail: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ActiveSessionCard()
                ApprovalCard()

                // Paylaşım anahtarı
                VStack(alignment: .leading, spacing: 10) {
                    Label("Ekran Paylaşımı", systemImage: "display")
                        .font(.headline)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(appState.hostEnabled ? "Paylaşım açık" : "Paylaşım kapalı")
                                .font(.callout.weight(.medium))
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
                        .accessibilityIdentifier("riflo-host-toggle")
                    }
                    if let error = appState.hostError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(3)
                    }
                }
                .padding(14)
                .background(RifloTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))

                // Eşleştirme
                VStack(alignment: .leading, spacing: 12) {
                    Label("Yeni Cihaz Eşleştir", systemImage: "qrcode")
                        .font(.headline)
                        .foregroundStyle(appState.pairingPin != nil ? .white : .primary)
                    if let pin = appState.pairingPin {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(spacing: 8) {
                                if let payload = appState.pairingQrPayload, let qr = Self.qrImage(from: payload) {
                                    Image(nsImage: qr)
                                        .resizable()
                                        .interpolation(.none)
                                        .frame(width: 140, height: 140)
                                        .padding(10)
                                        .background(Color.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .accessibilityIdentifier("riflo-pairing-qr")
                                }
                                Text("iOS uygulamasıyla tara")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text("ya da PIN ile:")
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.85))
                                Text(pin)
                                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                                    .tracking(8)
                                    .foregroundStyle(.white)
                                    .accessibilityIdentifier("riflo-pin-display")
                                Text("2 dakika geçerli · tek kullanımlık")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.75))
                                Button("İptal Et", role: .destructive) {
                                    appState.togglePairing()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Spacer()
                        }
                    } else {
                        HStack {
                            Text("Yeni bir cihazın bu Mac'e erişmesine izin ver")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Eşleştirme Başlat") {
                                appState.togglePairing()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(RifloTheme.cta)
                            .disabled(!appState.hostEnabled)
                            .accessibilityIdentifier("riflo-start-pairing")
                        }
                        if !appState.hostEnabled {
                            Text("Eşleştirme için önce ekran paylaşımını aç")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(14)
                .background {
                    if appState.pairingPin != nil {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(LinearGradient(
                                colors: [RifloTheme.accent, Color(red: 0.047, green: 0.475, blue: 0.443)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(RifloTheme.cardBackground)
                    }
                }

                // Kimlik — WAN bağlantısı için kullanıcı kendi ID'sini paylaşır
                VStack(alignment: .leading, spacing: 8) {
                    Label("Bu Mac'in Kimliği", systemImage: "person.text.rectangle")
                        .font(.headline)
                    Text("Uzak ağdan bağlanmak isteyenler bu kimliği kullanır")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text(appState.hostPeerId.isEmpty ? "—" : appState.hostPeerId)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(appState.hostPeerId, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Kopyala")
                        .disabled(appState.hostPeerId.isEmpty)
                    }
                }
                .padding(14)
                .background(RifloTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(24)
        }
        .navigationTitle("Bu Mac")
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
            VStack(alignment: .leading, spacing: 12) {
                if appState.trustedPeers.isEmpty {
                    ContentUnavailableView(
                        "Güvenilen cihaz yok",
                        systemImage: "lock.shield",
                        description: Text("Bir cihazla eşleştirme yaptığında burada listelenir")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    Text("Bu cihazlar bu Mac'e bağlanabilir. Erişimi istediğin zaman kaldırabilirsin.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(appState.trustedPeers) { peer in
                        HStack(spacing: 12) {
                            Image(systemName: "lock.shield.fill")
                                .foregroundStyle(.green)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.name.isEmpty ? "İsimsiz cihaz" : peer.name)
                                    .font(.body.weight(.medium))
                                Text(String(peer.id.prefix(20)) + "…")
                                    .font(.system(.caption, design: .monospaced))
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
                                    Label("Uyandır", systemImage: "bolt.fill")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("Wake-on-LAN paketi gönder")
                            }
                            Button(role: .destructive) {
                                appState.revokeTrustedPeer(peer.id)
                            } label: {
                                Label("Kaldır", systemImage: "xmark")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("riflo-revoke-\(peer.id.prefix(8))")
                        }
                        .padding(12)
                        .background(RifloTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("Güvenilen Cihazlar")
        .onAppear { appState.refreshTrustedPeers() }
    }
}

// MARK: - Ayarlar

private struct SettingsDetail: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Form {
            Section("Güvenlik") {
                Toggle("Her bağlantıda onay iste", isOn: Binding(
                    get: { appState.requireApproval },
                    set: { _ in appState.toggleRequireApproval() }
                ))
                Text("Açıkken güvenilen cihazlar bile her bağlantıda senin onayını bekler")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Son oturum bitince ekranı kilitle", isOn: Binding(
                    get: { appState.lockOnSessionEnd },
                    set: { _ in appState.toggleLockOnSessionEnd() }
                ))
                Text("Uzak oturum kapandığında Mac otomatik kilitlenir")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Ağ") {
                Toggle("Yalnızca yerel ağ", isOn: Binding(
                    get: { appState.lanOnly },
                    set: { _ in appState.toggleLanOnly() }
                ))
                Text("Açıkken internet üzerinden (relay) bağlantı kurulamaz; yalnızca LAN")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Ayarlar")
    }
}

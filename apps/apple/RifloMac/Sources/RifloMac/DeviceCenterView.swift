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

// MARK: - Ana görünüm — AnyDesk yoğunluğunda tek ekran

struct DeviceCenterView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var remotePeerId = ""
    @FocusState private var remoteFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            heroBar
            Rectangle().fill(RifloTheme.hairline).frame(height: 1)
            HStack(spacing: 0) {
                DevicesPane()
                Rectangle().fill(RifloTheme.hairline).frame(width: 1)
                ControlPane()
            }
        }
        .background(RifloTheme.canvas)
        #if DEBUG
        // UI test otomasyonu: -uitest-light light mode zorlar
        .preferredColorScheme(CommandLine.arguments.contains("-uitest-light") ? .light : nil)
        #endif
        .frame(minWidth: 840, idealWidth: 980, minHeight: 560)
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
            // UI test otomasyonu: -uitest-autoconnect discovery'deki ilk cihazı
            // /tmp/riflo-test-pin ile eşleştirip oturum açar.
            if CommandLine.arguments.contains("-uitest-autoconnect") {
                Task { @MainActor in
                    for _ in 0..<80 {
                        if let device = appState.devices.first,
                           let pin = try? String(contentsOfFile: "/tmp/riflo-test-pin", encoding: .utf8)
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                           pin.count == 6 {
                            appState.pair(device, pin: pin) { success in
                                if success {
                                    // -uitest-remoteconnect: LAN pair ile trust kurulduktan sonra
                                    // WAN/iroh yolu (0.0.0.0) doğrulanır — kullanıcının uzak cihaz
                                    // input'u ile gittiği yolun aynısı
                                    if CommandLine.arguments.contains("-uitest-remoteconnect") {
                                        appState.connectRemote(peerId: device.peerId) { peerId in
                                            openWindow(id: "session", value: peerId)
                                        }
                                    } else {
                                        appState.connect(to: device) { peerId in
                                            openWindow(id: "session", value: peerId)
                                        }
                                    }
                                }
                            }
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
            // UI test otomasyonu: -uitest-badconnect var olmayan peer'a WAN bağlantısı
            // dener — erişilemeyen cihaz hata UX'inin doğrulaması
            if CommandLine.arguments.contains("-uitest-badconnect") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    let deadPeer = String(repeating: "ab", count: 32)
                    appState.connectRemote(peerId: deadPeer) { peerId in
                        openWindow(id: "session", value: peerId)
                    }
                }
            }
            // UI test otomasyonu: -uitest-hostmode host+onay politikası+pairing arm edip
            // PIN'i dosyaya yazar — harness --connect ile onay akışı uçtan uca doğrulanır
            if CommandLine.arguments.contains("-uitest-hostmode") {
                if !appState.hostEnabled { appState.toggleHost() }
                // -uitest-noapproval ile auto-accept yolu doğrulanır (aktif oturum kartı)
                appState.requireApproval = !CommandLine.arguments.contains("-uitest-noapproval")
                if appState.pairingPin == nil { appState.togglePairing() }
                Task { @MainActor in
                    for _ in 0..<40 {
                        if let pin = appState.pairingPin {
                            try? pin.write(toFile: "/tmp/riflo-app-pin", atomically: true, encoding: .utf8)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
            // -uitest-autoapprove: onay çözümleme zincirini (resolveApproval(true) →
            // oturum açılır → frame akışı) koordinat tıklaması olmadan doğrular
            if CommandLine.arguments.contains("-uitest-autoapprove") {
                Task { @MainActor in
                    while true {
                        try? await Task.sleep(for: .milliseconds(500))
                        if appState.pendingApproval != nil {
                            appState.resolveApproval(approved: true)
                        }
                    }
                }
            }
            #endif
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            appState.refreshActiveSessionCount()
        }
    }

    // MARK: Hero — kendi kimliği + uzak cihaz input'u her zaman görünür

    private var heroBar: some View {
        HStack(alignment: .bottom, spacing: 18) {
            ownIdBlock
            Rectangle()
                .fill(RifloTheme.hairlineStrong)
                .frame(width: 1, height: 54)
                .padding(.bottom, 2)
            remoteConnectBlock
                .frame(width: 348)
        }
        .padding(.horizontal, 20)
        .padding(.top, 32)
        .padding(.bottom, 16)
        .background(RifloTheme.surface)
    }

    private var ownIdBlock: some View {
        let peerId = appState.hostPeerId.isEmpty ? appState.clientPeerId : appState.hostPeerId
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                SectionLabel("Bu Cihazın Kimliği")
                Spacer()
                Circle()
                    .fill(appState.hostEnabled ? RifloTheme.online : RifloTheme.textTertiary)
                    .frame(width: 6, height: 6)
                Text("Ekran paylaşımı")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(appState.hostEnabled ? RifloTheme.online : RifloTheme.textTertiary)
                Toggle("", isOn: Binding(
                    get: { appState.hostEnabled },
                    set: { _ in appState.toggleHost() }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .tint(RifloTheme.accent)
                .accessibilityLabel("Ekran paylaşımı")
                .accessibilityIdentifier("riflo-host-toggle")
            }

            HStack(spacing: 10) {
                Text(peerId.isEmpty ? "Kimlik yükleniyor…" : peerId)
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .foregroundStyle(peerId.isEmpty ? RifloTheme.textTertiary : RifloTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .layoutPriority(1)
                CopyButton(text: peerId)
                    .disabled(peerId.isEmpty)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var remoteConnectBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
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
    }

    private func connectRemote() {
        appState.connectRemote(peerId: remotePeerId) { peerId in
            openWindow(id: "session", value: peerId)
        }
        remotePeerId = ""
    }
}

// MARK: - Ortak yapı taşları

/// Bölüm etiketi — uppercase caption ritmi
private struct SectionLabel: View {
    let title: String

    var body: some View {
        Text(title.uppercased(with: Locale(identifier: "tr_TR")))
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(RifloTheme.textTertiary)
    }

    init(_ title: String) {
        self.title = title
    }
}

private struct InsetDivider: View {
    var body: some View {
        Rectangle()
            .fill(RifloTheme.hairline)
            .frame(height: 1)
            .padding(.leading, 14)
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

// MARK: - Sol kolon: ağdaki cihazlar

private struct DevicesPane: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel("Ağdaki Cihazlar")
                Spacer()
                if !appState.devices.isEmpty {
                    Text("\(appState.devices.count)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(RifloTheme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RifloTheme.elevated, in: Capsule())
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if appState.devices.isEmpty {
                        searchingState
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(appState.devices) { device in
                                DeviceCard(device: device) {
                                    appState.connect(to: device) { peerId in
                                        openWindow(id: "session", value: peerId)
                                    }
                                } onPair: { pin, completion in
                                    appState.pair(device, pin: pin, completion: completion)
                                }
                            }
                        }
                    }

                    TrustedSection()
                }
                .padding(.vertical, 1)
            }
        }
        .padding(16)
        .frame(width: 336)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RifloTheme.canvas)
    }

    private var searchingState: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text("Yerel ağda cihaz aranıyor…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(RifloTheme.textSecondary)
            }
            Text("Riflo açık olan Mac ve iOS cihazları burada otomatik görünür.")
                .font(.system(size: 11.5))
                .foregroundStyle(RifloTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rifloCard()
    }
}

// MARK: - Sağ kolon: host, eşleştirme, güvenilen cihazlar, ayarlar

private struct ControlPane: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ApprovalCard()
                ActiveSessionCard()
                HostControlSection()
                SettingsSection()
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(RifloTheme.canvas)
    }
}

private struct HostControlSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Eşleştirme")
            VStack(spacing: 0) {
                if let pin = appState.pairingPin {
                    PairingActiveContent(pin: pin)
                } else {
                    pairingIdleRow
                }
            }
            .rifloCard()

            if let error = appState.hostError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(RifloTheme.danger)
                    .lineLimit(3)
            }
        }
    }

    private var pairingIdleRow: some View {
        HStack(spacing: 11) {
            RifloTheme.IconTile(systemName: "qrcode", size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Yeni cihaz eşleştir")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(RifloTheme.textPrimary)
                Text(appState.hostEnabled
                     ? "QR ya da PIN ile güvenli erişim ver"
                     : "Önce ekran paylaşımını aç")
                    .font(.system(size: 11))
                    .foregroundStyle(appState.hostEnabled ? RifloTheme.textSecondary : RifloTheme.warning)
            }
            Spacer()
            Button("Başlat") {
                appState.togglePairing()
            }
            .buttonStyle(RifloTheme.PrimaryButtonStyle(enabled: appState.hostEnabled))
            .disabled(!appState.hostEnabled)
            .accessibilityIdentifier("riflo-start-pairing")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

// MARK: - Eşleştirme aktif içeriği

private struct PairingActiveContent: View {
    @Environment(AppState.self) private var appState
    let pin: String

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            if let payload = appState.pairingQrPayload, let qr = Self.qrImage(from: payload) {
                Image(nsImage: qr)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 104, height: 104)
                    .padding(8)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                    }
                    .accessibilityIdentifier("riflo-pairing-qr")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("QR'ı tara ya da PIN'i gir")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(RifloTheme.textSecondary)

                HStack(spacing: 5) {
                    ForEach(0..<6, id: \.self) { index in
                        Text(String(pin[pin.index(pin.startIndex, offsetBy: index)]))
                            .font(.system(size: 18, weight: .semibold, design: .monospaced))
                            .foregroundStyle(RifloTheme.textPrimary)
                            .frame(width: 29, height: 36)
                            .background {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(RifloTheme.canvas)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6)
                                            .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                                    }
                            }
                    }
                }
                .accessibilityIdentifier("riflo-pin-display")

                HStack(spacing: 12) {
                    Text("2 dk · tek kullanımlık")
                        .font(.system(size: 10.5))
                        .foregroundStyle(RifloTheme.textTertiary)
                    Button("İptal Et") {
                        appState.togglePairing()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(RifloTheme.accent)
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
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

/// Güvenilen cihaz satırı önizlemesi — son oturum thumbnail'i, yoksa shield ikonu.
private struct TrustedPreview: View {
    @Environment(AppState.self) private var appState
    let peerId: String
    @State private var previewImage: NSImage?

    var body: some View {
        Group {
            if let previewImage {
                Image(nsImage: previewImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 58, height: 33)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                    }
            } else {
                RifloTheme.IconTile(systemName: "checkmark.shield", size: 32, tint: RifloTheme.online)
            }
        }
        .task(id: appState.previewRevision) {
            previewImage = SessionPreviewStore.image(peerId: peerId)
        }
    }
}

// MARK: - Güvenilen cihazlar

private struct TrustedSection: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel("Güvenilen Cihazlar")
                Spacer()
                if !appState.trustedPeers.isEmpty {
                    Text("\(appState.trustedPeers.count)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(RifloTheme.textTertiary)
                }
            }

            if appState.trustedPeers.isEmpty {
                Text("Eşleştirilen cihazlar burada listelenir")
                    .font(.system(size: 11.5))
                    .foregroundStyle(RifloTheme.textTertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .rifloCard()
            } else {
                VStack(spacing: 8) {
                    ForEach(appState.trustedPeers) { peer in
                        trustedRow(peer)
                    }
                }
            }
        }
        .onAppear { appState.refreshTrustedPeers() }
    }

    private func trustedRow(_ peer: TrustedPeer) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    TrustedPreview(peerId: peer.id)
                    if appState.devices.contains(where: { $0.peerId == peer.id }) {
                        RifloTheme.StatusDot(size: 7)
                            .offset(x: 2, y: 2)
                    }
                }
                Text(peer.name.isEmpty ? "İsimsiz cihaz" : peer.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(RifloTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Button {
                    if let device = appState.devices.first(where: { $0.peerId == peer.id }) {
                        appState.connect(to: device) { peerId in
                            openWindow(id: "session", value: peerId)
                        }
                    } else {
                        appState.connectRemote(peerId: peer.id) { peerId in
                            openWindow(id: "session", value: peerId)
                        }
                    }
                } label: {
                    Text("Bağlan")
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize()
                }
                .buttonStyle(RifloTheme.PrimaryButtonStyle())
                .accessibilityIdentifier("riflo-trusted-connect-\(peer.id.prefix(8))")
            }

            HStack(spacing: 6) {
                Text(String(peer.id.prefix(12)) + "…")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(RifloTheme.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
                if let lastUsed = peer.lastUsed {
                    Text("· " + lastUsed.formatted(.relative(presentation: .named)))
                        .font(.system(size: 10))
                        .foregroundStyle(RifloTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if RifloHostHandle.cachedWolMac(peerId: peer.id) != nil {
                    Button {
                        appState.wakeDevice(peerId: peer.id)
                    } label: {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(RifloTheme.warning)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Wake-on-LAN ile uyandır")
                }
                Button {
                    appState.revokeTrustedPeer(peer.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(RifloTheme.textTertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Erişimi kaldır")
                .accessibilityIdentifier("riflo-revoke-\(peer.id.prefix(8))")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .rifloCard()
    }
}

// MARK: - Ayarlar

private struct SettingsSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Ayarlar")
            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "Her bağlantıda onay iste",
                    subtitle: "Güvenilen cihazlar bile onay bekler",
                    isOn: Binding(
                        get: { appState.requireApproval },
                        set: { _ in appState.toggleRequireApproval() }
                    )
                )
                InsetDivider()
                SettingsToggleRow(
                    title: "Oturum bitince kilitle",
                    subtitle: "Son uzak oturum kapanınca ekran kilitlenir",
                    isOn: Binding(
                        get: { appState.lockOnSessionEnd },
                        set: { _ in appState.toggleLockOnSessionEnd() }
                    )
                )
                InsetDivider()
                SettingsToggleRow(
                    title: "Oturum önizlemelerini sakla",
                    subtitle: "Cihaz kartlarında son görülen ekran gösterilir",
                    isOn: Binding(
                        get: { appState.storeSessionPreviews },
                        set: { _ in appState.toggleStoreSessionPreviews() }
                    )
                )
                InsetDivider()
                SettingsToggleRow(
                    title: "Yalnızca yerel ağ",
                    subtitle: "İnternet üzerinden bağlantı kurulamaz",
                    isOn: Binding(
                        get: { appState.lanOnly },
                        set: { _ in appState.toggleLanOnly() }
                    )
                )
            }
            .rifloCard()
        }
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(RifloTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(RifloTheme.textSecondary)
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(RifloTheme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

// MARK: - Cihaz kartı — bilgi hiyerarşisi: ikon, isim, durum, aksiyon

private struct DeviceCard: View {
    @Environment(AppState.self) private var appState
    let device: DiscoveredDevice
    let onConnect: () -> Void
    let onPair: (String, @MainActor @escaping (Bool) -> Void) -> Void

    @State private var showPinSheet = false
    @State private var hovering = false
    @State private var pinInput = ""
    @State private var pairing = false
    @State private var pinRejected = false
    @State private var previewImage: NSImage?

    private var trusted: Bool {
        appState.trustedPeerIds.contains(device.peerId)
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                if let previewImage {
                    Image(nsImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 64, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                        }
                } else {
                    RifloTheme.IconTile(systemName: device.platformIcon, size: 34)
                }
                RifloTheme.StatusDot(size: 7)
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.name.isEmpty ? "İsimsiz cihaz" : device.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(RifloTheme.textPrimary)
                        .lineLimit(1)
                    if trusted {
                        Text("Güvenilen")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(RifloTheme.online)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(RifloTheme.online.opacity(0.12), in: Capsule())
                    }
                }
                Text(device.ip)
                    .font(.system(size: 10.5))
                    .foregroundStyle(RifloTheme.textTertiary)
                    .accessibilityIdentifier("riflo-device-ip")
            }

            Spacer(minLength: 4)

            Button {
                if trusted {
                    onConnect()
                } else {
                    pinInput = ""
                    pinRejected = false
                    showPinSheet = true
                }
            } label: {
                Text(trusted ? "Bağlan" : "Eşleştir")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(RifloTheme.PrimaryButtonStyle())
            .accessibilityIdentifier("riflo-device-connect")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .rifloCard(hovering: hovering)
        .task(id: appState.previewRevision) {
            previewImage = SessionPreviewStore.image(peerId: device.peerId)
        }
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

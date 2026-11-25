import RifloCore
import CoreImage
import SwiftUI

struct DeviceCenterView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var remotePeerId = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.3)
            pairingBanner
            activeSessionBanner
            approvalBanner
            deviceList
            trustedSection
            Divider().opacity(0.3)
            footer
        }
        .frame(width: 320)
        .background(Color(white: 0.13))
        .onAppear {
            appState.startDiscoveryIfNeeded()
            appState.refreshTrustedPeers()
            appState.refreshActiveSessionCount()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            appState.refreshActiveSessionCount()
        }
    }

    private var header: some View {
        HStack {
            Text("Riflo")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            if appState.hostEnabled {
                Button(action: { appState.togglePairing() }) {
                    Text(appState.pairingPin == nil ? "Eşleştir" : "İptal")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(appState.pairingPin == nil ? Color.accentColor.opacity(0.7) : Color.red.opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
            }
            Toggle(isOn: Binding(
                get: { appState.hostEnabled },
                set: { _ in appState.toggleHost() }
            )) {
                Text("Paylaş")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var pairingBanner: some View {
        Group {
            if let pin = appState.pairingPin {
                VStack(spacing: 4) {
                    Text("Eşleştirme PIN'i (2 dk geçerli)")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(pin)
                        .font(.system(size: 26, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .tracking(6)
                    // §5.2: iOS client QR tarayarak pairing bilgilerini otomatik alır
                    if let payload = appState.pairingQrPayload, let qrImage = Self.qrImage(from: payload) {
                        Image(nsImage: qrImage)
                            .resizable()
                            .interpolation(.none)
                            .frame(width: 110, height: 110)
                            .padding(6)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .accessibilityIdentifier("riflo-pairing-qr")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(0.15))
            }
        }
    }

    /// CoreImage QR üretimi — spec §5.2 payload'unu taranabilir kare koda çevirir.
    private static func qrImage(from payload: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale: CGFloat = 8
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    private var deviceList: some View {
        VStack(spacing: 0) {
        ScrollView {
            LazyVStack(spacing: 1) {
                if appState.devices.isEmpty {
                    Text("Ağda cihaz aranıyor…")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
                ForEach(appState.devices) { device in
                    DeviceRow(device: device, trusted: appState.trustedPeerIds.contains(device.peerId)) {
                        appState.connect(to: device) { peerId in
                            openWindow(id: "session", value: peerId)
                        }
                    } onPair: { pin, completion in
                        appState.pair(device, pin: pin, completion: completion)
                    }
                }
            }
        }
        .frame(maxHeight: 300)

        // WAN: discovery yalnızca LAN'da çalışır — uzaktaki trusted cihaza peer ID ile
        // relay/holepunching üzerinden bağlanılır
        HStack(spacing: 6) {
            TextField("Uzak cihaz peer ID", text: $remotePeerId)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Button("Bağlan") {
                appState.connectRemote(peerId: remotePeerId) { peerId in
                    openWindow(id: "session", value: peerId)
                }
                remotePeerId = ""
            }
            .font(.system(size: 11, weight: .medium))
            .disabled(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        }
    }

    /// SECURITY.md §7: oturum göstergesi + acil kesme — kullanıcı aktif uzak oturumu
    /// her zaman görür ve tek dokunuşla tümünü sonlandırabilir. Gizli oturum modu yoktur.
    @ViewBuilder
    private var activeSessionBanner: some View {
        if appState.activeHostSessionCount > 0 {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                Text(appState.activeHostSessionCount == 1 ? "Uzak oturum aktif" : "\(appState.activeHostSessionCount) uzak oturum aktif")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Button(action: { appState.terminateAllSessions() }) {
                    Text("Kes")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.8))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Tüm uzak oturumları hemen sonlandır")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.red.opacity(0.15))
        }
    }

    /// SECURITY.md §7: bağlantı onayı — kullanıcı trusted peer'ın bağlantısını onaylar/reddeder.
    @ViewBuilder
    private var approvalBanner: some View {
        if let pending = appState.pendingApproval {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bağlantı isteği")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("\(pending.peerName) bu Mac'e bağlanmak istiyor")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 8) {
                    Button(action: { appState.resolveApproval(approved: false) }) {
                        Text("Reddet")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.15))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    Button(action: { appState.resolveApproval(approved: true) }) {
                        Text("İzin Ver")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.7))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.15))
        }
    }

    /// SECURITY.md §6: kullanıcı trusted peer listesini görebilmeli ve silebilmeli.
    private var trustedSection: some View {
        Group {
            if !appState.trustedPeerIds.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bağlanabilen cihazlar")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.horizontal, 14)
                    ForEach(appState.trustedPeers) { peer in
                        HStack(spacing: 8) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 9))
                                .foregroundStyle(.green.opacity(0.8))
                            VStack(alignment: .leading, spacing: 1) {
                                // spec: kullanıcı cihaz adını görebilmeli — isim yoksa key kısaltması
                                Text(peer.name.isEmpty ? String(peer.id.prefix(12)) + "…" : peer.name)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.85))
                                if let lastUsed = peer.lastUsed {
                                    Text("son: " + lastUsed.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 8))
                                        .foregroundStyle(.white.opacity(0.4))
                                }
                            }
                            Spacer()
                            // §12 WoL — MAC önbellekteyse uyandırma sunulur; başarı yalnızca
                            // "paket gönderildi"dir, cihazın açıldığı sonraki keşifle doğrulanır
                            if RifloHostHandle.cachedWolMac(peerId: peer.id) != nil {
                                Button(action: { appState.wakeDevice(peerId: peer.id) }) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.yellow.opacity(0.85))
                                }
                                .buttonStyle(.plain)
                                .help("Uyandır (WoL)")
                            }
                            Button(action: { appState.revokeTrustedPeer(peer.id) }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red.opacity(0.7))
                            }
                            .buttonStyle(.plain)
                            .help("Erişimi kaldır")
                        }
                        .padding(.horizontal, 14)
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = appState.hostError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red.opacity(0.9))
                    .lineLimit(2)
            }
            if appState.hostEnabled {
                Toggle(isOn: Binding(
                    get: { appState.requireApproval },
                    set: { appState.requireApproval = $0 }
                )) {
                    Text("Her bağlantıda onay iste")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                Toggle(isOn: Binding(
                    get: { appState.lanOnly },
                    set: { appState.lanOnly = $0 }
                )) {
                    Text("Yalnızca yerel ağ")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help("Etkinleşince yeni oturumlar için internet relay'i kapanır")
                Toggle(isOn: Binding(
                    get: { appState.lockOnSessionEnd },
                    set: { appState.lockOnSessionEnd = $0 }
                )) {
                    Text("Oturum bitince ekranı kilitle")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
            }
            HStack {
                Text(appState.hostPeerId.isEmpty ? "" : "Kimlik: \(appState.hostPeerId.prefix(12))…")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
                Button("Çıkış") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct DeviceRow: View {
    let device: DiscoveredDevice
    let trusted: Bool
    let onConnect: () -> Void
    let onPair: (String, @MainActor @escaping (Bool) -> Void) -> Void
    @State private var hovering = false
    @State private var pinInput = ""
    @State private var pairing = false
    @State private var pinRejected = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name.isEmpty ? "Bilinmeyen cihaz" : device.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                Text(device.ip.isEmpty ? "LAN" : "\(device.ip):\(device.port)")
                    .font(.system(size: 9, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color(red: 0.17, green: 0.56, blue: 0.68))
            }
            Spacer()

            if trusted {
                Button("Bağlan") {
                    onConnect()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(red: 0.11, green: 0.44, blue: 0.59), in: Capsule())
            } else {
                HStack(spacing: 6) {
                    TextField("PIN", text: $pinInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(width: 62)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.1), in: Capsule())
                        .overlay(
                            Capsule().stroke(pinRejected ? Color.red : .clear, lineWidth: 1)
                        )
                        .onChange(of: pinInput) { _, _ in pinRejected = false }
                    Button(pairing ? "…" : "Eşleştir") {
                        guard pinInput.count == 6, !pairing else { return }
                        pairing = true
                        onPair(pinInput) { ok in
                            pairing = false
                            if !ok {
                                pinRejected = true
                                pinInput = ""
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(pinInput.count == 6 ? 1.0 : 0.4))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.12), in: Capsule())
                    .disabled(pinInput.count != 6 || pairing)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(hovering ? .white.opacity(0.06) : .clear)
        .onHover { hovering = $0 }
    }
}

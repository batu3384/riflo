#if os(iOS)
import RifloCore
import SwiftUI

/// LAN'daki host cihazları listeleyen ana ekran — Aurora tasarım dili.
/// XCUITest kısıtları: cihaz butonu identifier'ı cihaz adıdır; PIN alert
/// akışı ve "Bağlan"/"Vazgeç"/"Kabul" buton adları korunur.
public struct DeviceListView: View {
    @ObservedObject var controller: ClientSessionController
    @State private var pinTarget: DiscoveredDevice?
    @State private var pinDigits = ""
    @State private var pairFailed = false
    @State private var remotePeerId = ""
    @State private var showQrScanner = false
    @State private var qrError = false
    @State private var showTrustedSheet = false

    public init(controller: ClientSessionController) {
        self.controller = controller
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                RifloTheme.AuroraBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header

                        if controller.devices.isEmpty {
                            searchingCard
                        } else {
                            ForEach(controller.devices, id: \.peerId) { device in
                                deviceCard(device)
                            }
                        }

                        wanCard
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                }
            }
            .alert("Eşleştirme PIN'i", isPresented: Binding(
                get: { pinTarget != nil },
                set: { if !$0 { pinTarget = nil } }
            )) {
                TextField("6 haneli PIN", text: $pinDigits)
                    .keyboardType(.numberPad)
                Button("Bağlan") {
                    guard let device = pinTarget else { return }
                    let pin = pinDigits
                    pinTarget = nil
                    controller.pair(to: device, pin: pin) { ok in
                        // trust önceden kurulmuşsa pair PIN single-use yüzünden fail edebilir —
                        // connect yine de denenir: trusted peer'da başarır, değilse hata ekranı
                        pairFailed = !ok
                        controller.connect(to: device)
                    }
                }
                .disabled(pinDigits.count != 6)
                Button("Vazgeç", role: .cancel) { pinTarget = nil }
            } message: {
                Text(pairFailed
                    ? "Eşleştirme başarısız — host ekranındaki PIN'i kontrol edin"
                    : "Host ekranında gösterilen PIN'i girin")
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        controller.refreshTrustedPeers()
                        showTrustedSheet = true
                    } label: {
                        Image(systemName: "lock.shield")
                    }
                    .accessibilityIdentifier("riflo-trusted-button")
                }
                if QrScannerView.isSupported {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showQrScanner = true
                        } label: {
                            Image(systemName: "qrcode.viewfinder")
                        }
                        .accessibilityIdentifier("riflo-qr-scan-button")
                    }
                }
            }
            .sheet(isPresented: $showQrScanner) {
                if #available(iOS 16.0, *) {
                    QrScannerView { text in
                        showQrScanner = false
                        if let payload = ClientSessionController.parsePairingQr(text) {
                            controller.pairAndConnect(qr: payload)
                        } else {
                            qrError = true
                        }
                    } onDismiss: {
                        showQrScanner = false
                    }
                    .ignoresSafeArea()
                }
            }
            .sheet(isPresented: $showTrustedSheet) {
                TrustedPeersSheet(controller: controller)
                    .presentationDetents([.medium])
            }
            .alert("Geçersiz QR", isPresented: $qrError) {
                Button("Tamam", role: .cancel) {}
            } message: {
                Text("Taranan kod Riflo eşleştirme kodu değil — host ekranındaki karekodu taratın")
            }
            .navigationBarHidden(true)
            .navigationDestination(isPresented: .constant(controller.state == .connected)) {
                SessionView(controller: controller)
            }
        }
        .onAppear {
            controller.startDiscovery()
            controller.startNetworkMonitoring()
        }
    }

    // MARK: Bölümler

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(RifloTheme.accentGradient)
                    .frame(width: 40, height: 40)
                    .shadow(color: RifloTheme.accent.opacity(0.5), radius: 8)
                Image(systemName: "display")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Riflo")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Bir cihaza bağlan")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.top, 6)
    }

    private var searchingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(RifloTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Cihaz aranıyor…")
                    .font(.callout.weight(.medium))
                Text("Aynı ağda Riflo açık bir Mac otomatik belirir")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .rifloGlass()
    }

    private func deviceCard(_ device: DiscoveredDevice) -> some View {
        Button {
            pairFailed = false
            pinDigits = ""
            pinTarget = device
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(RifloTheme.iconTileGradient(for: device.platformIcon))
                        .frame(width: 46, height: 46)
                        .shadow(color: RifloTheme.accent.opacity(0.35), radius: 6)
                    Image(systemName: device.platformIcon)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                }
                .overlay(alignment: .bottomTrailing) {
                    RifloTheme.OnlineDot(size: 11)
                        .offset(x: 3, y: 3)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 7) {
                        Text(device.ip)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if controller.trustedPeers.contains(where: { $0.id == device.peerId }) {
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
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(RifloTheme.accent)
                    .padding(8)
                    .background {
                        Circle().fill(RifloTheme.accent.opacity(0.14))
                    }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .rifloGlass()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // XCUITest cihazı identifier üzerinden bulur
        .accessibilityIdentifier(device.name)
    }

    private var wanCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Uzak Cihaz", systemImage: "globe")
                .font(.callout.weight(.semibold))
            Text("Farklı ağdaki bir cihaza peer kimliğiyle bağlan")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("Peer kimliği", text: $remotePeerId)
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(.black.opacity(0.18))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                    }
            }
            Button {
                let device = DiscoveredDevice(
                    peerId: remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines),
                    name: "Uzak cihaz", ip: "0.0.0.0", port: 0
                )
                remotePeerId = ""
                // trusted peer ise pairing'siz doğrudan bağlanır;
                // değilse connect hatası gösterilir (WAN'da PIN host ekranından okunamaz)
                controller.connect(to: device)
            } label: {
                Text("Bağlan")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background {
                        Capsule().fill(RifloTheme.accentGradient)
                            .shadow(color: RifloTheme.accent.opacity(0.45), radius: 6)
                    }
            }
            .buttonStyle(.plain)
            .disabled(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
            .opacity(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32 ? 0.5 : 1)
        }
        .padding(15)
        .rifloGlass()
    }
}

/// §6 güvenilen cihaz yönetim sheet'i — DeviceListView body'sinden ayrılmıştır
/// (type-checker karmaşıklık sınırı).
private struct TrustedPeersSheet: View {
    @ObservedObject var controller: ClientSessionController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if controller.trustedPeers.isEmpty {
                    Text("Güvenilen cihaz yok — bir host ile eşleştirme yaptığınızda burada listelenir")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(controller.trustedPeers) { peer in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.name.isEmpty ? "İsimsiz cihaz" : peer.name)
                                .font(.subheadline)
                            Text(String(peer.id.prefix(16)) + "…")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        // §12 WoL — önbellekte MAC varsa uyandırma sunulur
                        if RifloHostHandle.cachedWolMac(peerId: peer.id) != nil {
                            Button {
                                if let macHex = RifloHostHandle.cachedWolMac(peerId: peer.id),
                                   let broadcast = RifloHostHandle.lanBroadcastIpv4() {
                                    try? RifloHostHandle.sendWakeOnLan(macHex: macHex, broadcastIpv4: broadcast)
                                }
                            } label: {
                                Image(systemName: "bolt.fill")
                                    .foregroundStyle(.yellow)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Uyandır")
                        }
                    }
                }
                .onDelete { indexSet in
                    for index in indexSet {
                        controller.revokeTrustedPeer(controller.trustedPeers[index].id)
                    }
                }
            }
            .navigationTitle("Güvenilen Cihazlar")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
    }
}

private extension DiscoveredDevice {
    var platformIcon: String {
        let lowered = name.lowercased()
        if lowered.contains("ipad") { return "ipad" }
        if lowered.contains("mac") || lowered.contains("macbook") { return "laptopcomputer" }
        return "desktopcomputer"
    }
}
#endif

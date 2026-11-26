#if os(iOS)
import RifloCore
import SwiftUI
import UIKit

/// LAN'daki host cihazları listeleyen ana ekran — v3 disiplini (macOS ile aynı dil).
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
    @State private var showSettingsSheet = false

    public init(controller: ClientSessionController) {
        self.controller = controller
    }

    public var body: some View {
            VStack(spacing: 0) {
                    header
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .padding(.bottom, 14)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            heroSection

                            // bağlantı durumu — errorMessage daha önce hiç render edilmiyordu;
                            // başarısız connect'te kullanıcı hiçbir geri bildirim almıyordu
                            if controller.state == .connecting {
                                HStack(spacing: 10) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Bağlanılıyor…")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(RifloTheme.textPrimary)
                                    Spacer()
                                    Button("İptal") { controller.disconnect() }
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(RifloTheme.accent)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .rifloCard()
                            } else if case .failed(let message) = controller.state {
                                HStack(spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                    Text(message)
                                        .font(.system(size: 13))
                                        .foregroundStyle(RifloTheme.textPrimary)
                                        .lineLimit(3)
                                    Spacer()
                                    Button("Kapat") { controller.disconnect() }
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(RifloTheme.accent)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .rifloCard()
                            }

                            VStack(alignment: .leading, spacing: 10) {
                                Text("AĞDAKİ CİHAZLAR")
                                    .font(.system(size: 11, weight: .semibold))
                                    .tracking(0.6)
                                    .foregroundStyle(RifloTheme.textTertiary)
                                if controller.devices.isEmpty {
                                    searchingCard
                                } else {
                                    VStack(spacing: 8) {
                                        ForEach(controller.devices, id: \.peerId) { device in
                                            deviceCard(device)
                                        }
                                    }
                                }
                            }

                            // güvenilen ama şu an ağda görünmeyen cihazlar — keşfedilenler
                            // yukarıda tek kartla tekilleşir, burada yalnızca çevrimdışı/uzak olanlar
                            let offlineTrusted = controller.trustedPeers.filter { peer in
                                !controller.devices.contains(where: { $0.peerId == peer.id })
                            }
                            if !offlineTrusted.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("GÜVENİLEN CİHAZLAR")
                                        .font(.system(size: 11, weight: .semibold))
                                        .tracking(0.6)
                                        .foregroundStyle(RifloTheme.textTertiary)
                                    VStack(spacing: 8) {
                                        ForEach(offlineTrusted) { peer in
                                            trustedCard(peer)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 30)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(RifloTheme.canvas.ignoresSafeArea())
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
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheet(controller: controller)
                    .presentationDetents([.medium])
            }
            .alert("Geçersiz QR", isPresented: $qrError) {
                Button("Tamam", role: .cancel) {}
            } message: {
                Text("Taranan kod Riflo eşleştirme kodu değil — host ekranındaki karekodu taratın")
            }
            // Immersive oturum — bağlantı kurulunca tam ekran açılır, kopunca kapanır
            .fullScreenCover(isPresented: Binding(
                get: { controller.state == .connected },
                set: { _ in }
            )) {
                SessionView(controller: controller)
            }
        .onAppear {
            controller.startDiscovery()
            controller.startNetworkMonitoring()
            // ana liste güvenilen bölümü ve rozetleri bu veriye dayanır —
            // yalnızca sheet açılışında tazelenirse ilk açılışta hep boş kalırdı
            controller.refreshTrustedPeers()
            #if DEBUG
            // UI test otomasyonu: -uitest-badconnect var olmayan peer'a WAN bağlantısı
            // dener — erişilemeyen cihaz hata banner'ının doğrulaması
            if CommandLine.arguments.contains("-uitest-badconnect") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    let deadPeer = String(repeating: "ab", count: 32)
                    controller.connect(to: DiscoveredDevice(peerId: deadPeer, name: "Uzak cihaz", ip: "0.0.0.0", port: 0))
                }
            }
            #endif
        }
    }

    // MARK: Bölümler

    private var header: some View {
        HStack(spacing: 10) {
            Text("Riflo")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(RifloTheme.textPrimary)
            Spacer()
            // nav bar gizli — aksiyonlar custom header'da yaşar
            Button {
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(RifloTheme.textSecondary)
                    .frame(width: 36, height: 36)
                    .background {
                        Circle()
                            .fill(RifloTheme.card)
                            .overlay(Circle().strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1))
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("riflo-settings-button")
            Button {
                controller.refreshTrustedPeers()
                showTrustedSheet = true
            } label: {
                Image(systemName: "lock.shield")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(RifloTheme.textSecondary)
                    .frame(width: 36, height: 36)
                    .background {
                        Circle()
                            .fill(RifloTheme.card)
                            .overlay(Circle().strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1))
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("riflo-trusted-button")
            if QrScannerView.isSupported {
                Button {
                    showQrScanner = true
                } label: {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(RifloTheme.textSecondary)
                        .frame(width: 36, height: 36)
                        .background {
                            Circle()
                                .fill(RifloTheme.card)
                                .overlay(Circle().strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("riflo-qr-scan-button")
            }
        }
        .padding(.top, 4)
    }

    private var heroSection: some View {
        VStack(spacing: 10) {
            ownIdCard
            wanCard
        }
    }

    private var ownIdCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("BU CİHAZIN KİMLİĞİ")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(RifloTheme.textTertiary)
            HStack(spacing: 9) {
                Text(controller.localPeerId.isEmpty ? "Kimlik yükleniyor…" : controller.localPeerId)
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .foregroundStyle(controller.localPeerId.isEmpty ? RifloTheme.textTertiary : RifloTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                CopyButton(text: controller.localPeerId)
                    .disabled(controller.localPeerId.isEmpty)
            }
        }
        .padding(14)
        .rifloCard()
    }

    private var searchingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
                .tint(RifloTheme.textSecondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cihaz aranıyor…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(RifloTheme.textPrimary)
                Text("Aynı ağda Riflo açık bir Mac otomatik belirir")
                    .font(.system(size: 12))
                    .foregroundStyle(RifloTheme.textSecondary)
            }
            Spacer()
        }
        .padding(14)
        .rifloCard()
    }

    private func deviceCard(_ device: DiscoveredDevice) -> some View {
        Button {
            pairFailed = false
            pinDigits = ""
            pinTarget = device
        } label: {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    if let preview = SessionPreviewStore.image(peerId: device.peerId) {
                        Image(uiImage: preview)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 68, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                            }
                    } else {
                        RifloTheme.IconTile(systemName: device.platformIcon, size: 44)
                    }
                    RifloTheme.StatusDot(size: 9)
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(device.name)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(RifloTheme.textPrimary)
                        if controller.trustedPeers.contains(where: { $0.id == device.peerId }) {
                            Text("Güvenilen")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(RifloTheme.online)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(RifloTheme.online.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(device.ip)
                        .font(.system(size: 12))
                        .foregroundStyle(RifloTheme.textTertiary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(RifloTheme.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .rifloCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // XCUITest cihazı identifier üzerinden bulur
        .accessibilityIdentifier(device.name)
    }

    private func trustedCard(_ peer: TrustedPeer) -> some View {
        Button {
            // ağda görünmüyorsa iroh relay/holepunch yolu — QR akışıyla aynı
            let device = DiscoveredDevice(peerId: peer.id, name: peer.name.isEmpty ? "İsimsiz cihaz" : peer.name, ip: "0.0.0.0", port: 0)
            controller.connect(to: device)
        } label: {
            HStack(spacing: 12) {
                if let preview = SessionPreviewStore.image(peerId: peer.id) {
                    Image(uiImage: preview)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 68, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(RifloTheme.hairlineStrong, lineWidth: 1)
                        }
                } else {
                    RifloTheme.IconTile(systemName: "desktopcomputer", size: 44)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.name.isEmpty ? "İsimsiz cihaz" : peer.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(RifloTheme.textPrimary)
                    Text(String(peer.id.prefix(16)) + "…")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(RifloTheme.textTertiary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(RifloTheme.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .rifloCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("trusted-card-\(peer.id)")
    }

    private var wanCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("UZAK CİHAZA BAĞLAN")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(RifloTheme.textTertiary)
            HStack(spacing: 8) {
                TextField("Peer kimliği", text: $remotePeerId)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(RifloTheme.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(RifloTheme.canvas)
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(RifloTheme.hairline, lineWidth: 1)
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
                }
                .buttonStyle(RifloTheme.PrimaryButtonStyle(
                    enabled: remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count >= 32
                ))
                .disabled(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
            }
        }
        .padding(14)
        .rifloCard()
    }

}

private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(copied ? RifloTheme.online : RifloTheme.textSecondary)
                .frame(width: 30, height: 30)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(RifloTheme.elevated)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(RifloTheme.hairline, lineWidth: 1)
                        }
                }
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Kimliği kopyala")
    }
}

private struct SettingsSheet: View {
    @ObservedObject var controller: ClientSessionController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Oturum önizlemelerini sakla", isOn: $controller.storeSessionPreviews)
                } footer: {
                    Text("Cihaz kartlarında son görülen ekran gösterilir. Kapatıldığında mevcut önizleme cache'i silinir.")
                }
            }
            .navigationTitle("Ayarlar")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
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

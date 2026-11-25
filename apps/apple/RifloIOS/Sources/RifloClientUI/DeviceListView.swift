#if os(iOS)
import RifloCore
import SwiftUI

/// LAN'daki host cihazları listeleyen ana ekran — spec'in compact bar gereksinimine uygun.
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
            Group {
                if controller.devices.isEmpty {
                    ContentUnavailableView(
                        "Cihaz aranıyor",
                        systemImage: "bonjour",
                        description: Text("Aynı ağda bir Riflo host açın")
                    )
                } else {
                    List(controller.devices, id: \.peerId) { device in
                        Button {
                            pairFailed = false
                            pinDigits = ""
                            pinTarget = device
                        } label: {
                            Label(device.name, systemImage: "desktopcomputer")
                        }
                    }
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
            .safeAreaInset(edge: .bottom) {
                // WAN: discovery yalnızca LAN — uzaktaki trusted cihaza peer ID ile bağlan
                HStack(spacing: 8) {
                    TextField("Uzak cihaz peer ID", text: $remotePeerId)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    Button("Bağlan") {
                        let device = DiscoveredDevice(
                            peerId: remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines),
                            name: "Uzak cihaz", ip: "0.0.0.0", port: 0
                        )
                        remotePeerId = ""
                        // trusted peer ise pairing'siz doğrudan bağlanır;
                        // değilse connect hatası gösterilir (WAN'da PIN host ekranından okunamaz)
                        controller.connect(to: device)
                    }
                    .disabled(remotePeerId.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.bar)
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
            .navigationTitle("Riflo")
            .navigationDestination(isPresented: .constant(controller.state == .connected)) {
                SessionView(controller: controller)
            }
        }
        .onAppear {
            controller.startDiscovery()
            controller.startNetworkMonitoring()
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
#endif

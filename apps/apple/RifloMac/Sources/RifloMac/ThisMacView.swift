import CoreImage.CIFilterBuiltins
import RifloCore
import RifloKit
import SwiftUI

/// "Bu Mac" — bu Mac'e uzaktan erişim. Kurulumu yukarıdan aşağı tek akış:
/// erişimi aç → izinleri ver → yeni cihaz ekle.
struct ThisMacView: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @Bindable var host: HostService
    var showsBackdrop: Bool = true
    @Bindable private var preferences = Preferences.shared
    @State private var copied = false
    @State private var unattendedPeer: TrustedPeer?

    var body: some View {
        let _ = appLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(L10n.s("Bu Mac"))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                if host.activeSessions > 0 { activeBanner }
                hero
                if host.running && !host.permissionsReady { permissions }
                if host.running { pairing }
                if host.running { remoteAccess }
                if host.running && !host.clients.isEmpty { clients }
                options
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .rifloHideScrollLine()
        .background { if showsBackdrop { AmbientBackground() } }
        .navigationTitle(L10n.s("Bu Mac"))
        .alert(L10n.s("Onaysız bağlantıya izin verilsin mi?"), isPresented: Binding(
            get: { unattendedPeer != nil }, set: { if !$0 { unattendedPeer = nil } }
        ), presenting: unattendedPeer) { peer in
            Button(L10n.s("Vazgeç"), role: .cancel) {}
            Button(L10n.s("İzin Ver"), role: .destructive) { host.setPeerUnattended(peer, enabled: true) }
        } message: { peer in
            Text(L10n.f("%@ bu bilgisayarı bağlantı başına onay almadan görebilir ve kontrol edebilir.", peer.name.isEmpty ? L10n.s("Adsız cihaz") : peer.name))
        }
        .onAppear { host.refreshPermissions(); host.refreshClients() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            host.refreshPermissions()
        }
    }

    private var hero: some View {
        HStack(spacing: 18) {
            Image(systemName: Device.macSymbol(forName: host.deviceName))
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(host.running ? Riflo.accent : .secondary)
                .frame(width: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(host.deviceName).font(.title2.weight(.semibold))
                HStack(spacing: 6) {
                    Circle().fill(host.running ? (host.activeSessions > 0 ? Riflo.warning : Riflo.online) : .secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                    Text(host.statusText).foregroundStyle(.secondary)
                }
                if let error = host.error {
                    Text(error).font(.callout).foregroundStyle(Riflo.danger)
                }
            }
            Spacer()
            Toggle(L10n.s("Uzaktan erişim"), isOn: Binding(get: { host.running }, set: { host.setEnabled($0) }))
                .toggleStyle(.switch)
                .controlSize(.large)
                .labelsHidden()
                .accessibilityLabel(L10n.s("Uzaktan erişim"))
                .accessibilityIdentifier("riflo-sharing-toggle")
        }
        .padding(22)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [Riflo.accent.opacity(host.running ? 0.22 : 0.06), .white.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.09)))
    }

    private var activeBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "eye.fill").foregroundStyle(Riflo.warning)
            Text(L10n.s("Bu cihaz şu anda uzaktan kontrol ediliyor")).font(.headline)
            Spacer()
            Button("\(L10n.s("Tüm bağlantıları kes"))", role: .destructive) { host.disconnectAll() }
                .buttonStyle(.glassProminent)
                .tint(Riflo.danger)
                .accessibilityIdentifier("riflo-terminate-all")
        }
        .padding(16)
        .glassEffect(.regular.tint(Riflo.warning.opacity(0.22)), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var permissions: some View {
        card(L10n.s("İzinler"), subtitle: L10n.s("macOS, ekranın paylaşılması ve uzaktan kontrol için iki izin ister.")) {
            PermissionRow(title: L10n.s("Ekran Kaydı"), detail: L10n.s("Ekran görüntüsünü karşı cihaza göndermek için"),
                          granted: host.screenRecordingGranted, action: host.requestScreenRecording)
            Divider()
            PermissionRow(title: L10n.s("Erişilebilirlik"), detail: L10n.s("Karşı cihazın fare ve klavyesini bu Mac'e uygulamak için"),
                          granted: host.accessibilityGranted, action: host.requestAccessibility)
        }
    }

    private var pairing: some View {
        card(L10n.s("Yeni cihaz ekle"), subtitle: L10n.s("iPhone, iPad veya başka bir Mac'te Riflo'yu açın, bu Mac'e dokunun ve kodu girin. Her cihaz bir kez eşleşir.")) {
            if let code = host.pairingCode {
                HStack(alignment: .center, spacing: 26) {
                    if let qr = host.pairingQr, let image = QRCode.image(qr) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 150, height: 150)
                            .padding(10)
                            .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text(code.map(String.init).joined(separator: " "))
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .textSelection(.enabled)
                            .accessibilityIdentifier("riflo-pairing-code")
                        Text(L10n.s("Kod tek kullanımlık; kullanılınca ya da 2 dakikada yenilenir."))
                            .font(.callout).foregroundStyle(.secondary)
                        Button("\(L10n.s("Bitti"))") { host.endPairing() }
                            .buttonStyle(.glass)
                    }
                }
            } else {
                Button("\(L10n.s("Eşleştirme kodu göster"))", systemImage: "plus.circle.fill") { host.beginPairing() }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("riflo-pairing-start")
            }
        }
    }

    /// Başka ağdan bağlanma: cihaz kimliği + (ilk sefer) eşleştirme kodu.
    private var remoteAccess: some View {
        card(L10n.s("Başka ağdan bağlanma"), subtitle: preferences.lanOnly
             ? L10n.s("Kapalı — Ayarlar'da \"Yalnızca yerel ağ\" açık. İnternet üzerinden bağlantı kurulmaz.")
             : L10n.s("İnternet üzerinden uçtan uca şifreli bağlantı. Doğrudan bağlantı kurulamazsa şifreli röle kullanılır; röle içeriği göremez.")) {
            if !preferences.lanOnly {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "globe")
                        .font(.title2)
                        .foregroundStyle(Riflo.brand)
                        .frame(width: 40, height: 40)
                        .glassEffect(.regular, in: .circle)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.s("Diğer cihazda: Riflo › Uzaktaki cihaza bağlan › bu kimliği yapıştırın. Daha önce eşleşmediyseniz yukarıdaki kodu da girin."))
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text(host.peerId)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                            Button("\(L10n.s(copied ? "Kopyalandı" : "Kimliği kopyala"))") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(host.peerId, forType: .string)
                                copied = true
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
            }
        }
    }

    private var clients: some View {
        card(L10n.s("Bu Mac'e bağlanabilen cihazlar"), subtitle: L10n.s("Bu cihazı kontrol edebilen cihazlar")) {
            ForEach(host.clients) { peer in
                HStack {
                    Image(systemName: "iphone.and.arrow.forward").foregroundStyle(.secondary).frame(width: 24)
                    VStack(alignment: .leading) {
                        Text(peer.name.isEmpty ? L10n.s("Adsız cihaz") : peer.name)
                        Text(L10n.s(peer.allowsWithoutApproval ? "Onaysız bağlanabilir" : "Her bağlantıda onay gerekir"))
                            .font(.caption).foregroundStyle(.secondary)
                        if let used = peer.lastUsed ?? peer.pairedAt {
                            Text(Riflo.relativeString(used)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        if peer.allowsWithoutApproval {
                            Button(L10n.s("Her bağlantıda onay iste")) { host.setPeerUnattended(peer, enabled: false) }
                        } else {
                            Button(L10n.s("Onaysız bağlantıya izin ver")) { unattendedPeer = peer }
                        }
                        Button(L10n.s("Erişimi kaldır"), role: .destructive) { host.revoke(peer) }
                    } label: {
                        Label(L10n.s("Cihaz eylemleri"), systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                if peer.id != host.clients.last?.id { Divider() }
            }
        }
    }

    private var options: some View {
        card(L10n.s("Seçenekler"), subtitle: nil) {
            SwitchRow(title: L10n.s("Mac açılınca Riflo'yu başlat"), detail: L10n.s("Mac yeniden başlasa da uzaktan erişim kendiliğinden açılır."),
                      isOn: Binding(get: { host.launchAtLogin }, set: { host.setLaunchAtLogin($0) }))
            Divider()
            SwitchRow(title: L10n.s("Bağlantı bitince ekranı kilitle"), detail: nil, isOn: $preferences.lockOnSessionEnd)
            SwitchRow(title: L10n.s("Bağlantı sırasında ekranı karart"),
                      detail: L10n.s("Uzak istemci masaüstünü görmeye devam eder; bu Mac'in ekranında yalnızca siyah görünür"),
                      isOn: $preferences.privacyBlanking)
            Divider()
            SwitchRow(title: L10n.s("Mac'i uyanık tut"), detail: L10n.s("Uzaktan erişim açıkken Mac boşta uyumaz; internetten bağlanabilmek için gerekli. Ekran yine kapanır."),
                      isOn: $preferences.preventSleep)
                .onChange(of: preferences.preventSleep) { host.updateSleepAssertion() }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("Cihaz kimliği"))
                    Text(host.peerId.isEmpty ? L10n.s("Uzaktan erişim açılınca oluşur") : host.peerId)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("\(L10n.s(copied ? "Kopyalandı" : "Kopyala"))") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(host.peerId, forType: .string)
                    copied = true
                }
                .disabled(host.peerId.isEmpty)
            }
        }
    }

    private func card<Content: View>(_ title: String, subtitle: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }
}

private struct SwitchRow: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Riflo.online : Riflo.warning)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("\(L10n.s("İzin ver"))", action: action).buttonStyle(.glassProminent)
            }
        }
    }
}

enum QRCode {
    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}

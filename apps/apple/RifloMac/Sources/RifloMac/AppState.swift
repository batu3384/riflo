import Foundation
import Network
import Observation
import RifloCore

@Observable
@MainActor
final class AppState {
    var hostEnabled = false
    var pairingPin: String?
    var pairingInProgress = false
    var hostError: String?
    var devices: [DiscoveredDevice] = []
    var trustedPeerIds: Set<String> = []
    var trustedPeers: [TrustedPeer] = []
    var sessionControllers: [String: ClientSessionController] = [:]
    var hostPeerId: String = ""
    var clientPeerId: String = ""
    var previewRevision = 0

    var menuBarIcon: String {
        // SECURITY.md §7: oturum göstergesi — aktif uzak oturum varken ikon değişir;
        // gizli oturum modu yoktur, kullanıcı her zaman bağlantıyı görebilir
        if activeHostSessionCount > 0 {
            return "display.trianglebadge.exclamationmark"
        }
        return hostEnabled ? "display.2" : "display"
    }

    /// Aktif uzak oturum sayısı — host tarafı gösterge. Polling ile güncellenir.
    var activeHostSessionCount = 0

    /// SECURITY.md §7: bekleyen bağlantı onayı — kullanıcıya alert gösterilir.
    var pendingApproval: (peerName: String, requestId: UInt32)?

    /// SECURITY.md §7: her bağlantıda onay politikası — tercih kalıcı.
    var requireApproval: Bool = UserDefaults.standard.bool(forKey: "riflo.requireApproval") {
        didSet {
            UserDefaults.standard.set(requireApproval, forKey: "riflo.requireApproval")
            applyApprovalPolicy()
        }
    }

    /// SECURITY.md §7: yalnızca yerel ağ — relay kapalı. Yeniden başlatmada uygulanır.
    var lanOnly: Bool = UserDefaults.standard.bool(forKey: "riflo.lanOnly") {
        didSet {
            UserDefaults.standard.set(lanOnly, forKey: "riflo.lanOnly")
            rifloSetLanOnly(lanOnly)
        }
    }

    /// SECURITY.md §7: uzak oturum bitince ekranı kilitle — tercih kalıcı.
    var lockOnSessionEnd: Bool = UserDefaults.standard.bool(forKey: "riflo.lockOnSessionEnd") {
        didSet { UserDefaults.standard.set(lockOnSessionEnd, forKey: "riflo.lockOnSessionEnd") }
    }


    /// Son oturum önizlemeleri — yalnızca yerel thumbnail cache; kapatınca cache temizlenir.
    var storeSessionPreviews: Bool = UserDefaults.standard.object(forKey: "riflo.storeSessionPreviews") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(storeSessionPreviews, forKey: "riflo.storeSessionPreviews")
            if !storeSessionPreviews {
                SessionPreviewStore.removeAll()
                previewRevision += 1
            }
        }
    }

    private(set) var host: HostController?
    private let discovery = RifloDiscoveryService()
    private var clientHandle: RifloClientHandle?
    private var discoveryStarted = false

    private var pathMonitor: NWPathMonitor?

    /// Ağ değişimlerinde iroh'u besle — QUIC migration oturumun WiFi↔ethernet/VPN
    /// geçişinde hayatta kalmasını sağlar. iroh çoğu sistemde otomatik algılar ama
    /// bildirmek zararsızdır ve algılamadığı durumlarda tek koruma budur.
    func startNetworkMonitoring() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clientHandle?.notifyNetworkChange()
                self?.host?.notifyNetworkChange()
            }
        }
        monitor.start(queue: DispatchQueue(label: "riflo-path-monitor"))
        pathMonitor = monitor
    }

    func startDiscoveryIfNeeded() {
        guard !discoveryStarted else { return }
        discoveryStarted = true
        startNetworkMonitoring()
        // endpoint create öncesi politika uygulanmalı — startup'ta kalıcı tercih yüklenir
        rifloSetLanOnly(lanOnly)
        // keychain erişimi (RifloClientHandle init) ilk açılışta sistem prompt'u gösterir ve
        // senkron çağrı kullanıcı yanıtına kadar bloklar — ana thread'de yapılırsa pencere
        // hiç oluşmaz (!cgsConnection). Kimlik yüklemesi arka planda; pencere anında açılır.
        Task.detached { [weak self] in
            do {
                let handle = try RifloClientHandle()
                // pairing isteğinde host'a ilan edilir — spec: kullanıcı cihaz adını görebilmeli
                try? handle.setDeviceName(Host.current().localizedName ?? "Riflo Mac")
                let peerId = (try? handle.peerId) ?? ""
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.clientHandle = handle
                    self.clientPeerId = peerId
                    do {
                        try self.discovery.start { [weak self] device in
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                if let index = self.devices.firstIndex(where: { $0.peerId == device.peerId }) {
                                    self.devices[index] = device
                                } else if device.peerId != self.hostPeerId {
                                    self.devices.append(device)
                                }
                            }
                        }
                    } catch {
                        self.hostError = "Keşif başlatılamadı: \(error.localizedDescription)"
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.hostError = "Keşif başlatılamadı: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Bizim güvendiğimiz host'lar — client store'dan okunur. Eşleştirme karşılıklıdır
    /// ama yönler ayrı store'larda tutulur: bu liste "bağlanabileceğim cihazlar"dır,
    /// host store'daki liste ise "bu Mac'e bağlanabilen client'lardır" (ayrı erişim yüzeyi).
    /// Client handle her zaman var olduğundan host kapalıyken de liste doğru görünür.
    func refreshTrustedPeers() {
        guard let clientHandle else { return }
        trustedPeerIds = Set(clientHandle.trustedPeerIds)
        trustedPeers = clientHandle.trustedPeers
    }

    func revokeTrustedPeer(_ peerId: String) {
        guard let clientHandle else { return }
        do {
            try clientHandle.revokePeer(peerId)
            trustedPeerIds.remove(peerId)
            trustedPeers.removeAll { $0.id == peerId }
        } catch {
            hostError = "Peer silinemedi: \(error.localizedDescription)"
        }
    }

    /// SECURITY.md §7 acil kesme — tüm aktif oturumları anında sonlandırır.
    func applyApprovalPolicy() {
        guard let host else { return }
        host.setupApprovalPolicy(require: requireApproval) { [weak self] peerHex, requestId in
            // spec: kullanıcıya bağlantı isteği gösterilir — peer ismini trusted kayıtlarından çöz
            Task { @MainActor in
                guard let self else { return }
                // pairing az önce yazılmış olabilir — host store doğrudan okunur;
                // AppState listesi client-store'dur (bizim bağlandıklarımız), onay
                // peer'ı ise host-store'da yaşar (bize bağlananlar) — yanlış store
                // okunursa isimli cihazlar bile alert'te hex görünür
                let name = host.handleTrustedPeers.first(where: { $0.id == peerHex })?.name ?? String(peerHex.prefix(12)) + "…"
                self.pendingApproval = (name, requestId)
            }
        }
    }

    func resolveApproval(approved: Bool) {
        guard let pending = pendingApproval, let host else { return }
        host.resolveApproval(pending.requestId, approved: approved)
        pendingApproval = nil
    }

    func toggleRequireApproval() {
        requireApproval = !requireApproval
    }

    func toggleLockOnSessionEnd() {
        lockOnSessionEnd = !lockOnSessionEnd
    }

    func toggleStoreSessionPreviews() {
        storeSessionPreviews = !storeSessionPreviews
    }

    func toggleLanOnly() {
        lanOnly = !lanOnly
    }

    func terminateAllSessions() {
        guard let host else { return }
        let closed = host.terminateAllSessions()
        activeHostSessionCount = 0
        if closed > 0 {
            hostError = nil
        }
    }

    func refreshActiveSessionCount() {
        guard let host else {
            activeHostSessionCount = 0
            return
        }
        let previous = activeHostSessionCount
        activeHostSessionCount = host.activeSessionCount
        // SECURITY.md §7: uzak oturum bitince ekranı kilitle — uzaktan erişim sonrası
        // host ekranı açık kalmasın. macOS CGSession suspend kullanıcı oturumunu kilitler.
        if previous > 0, activeHostSessionCount == 0, lockOnSessionEnd {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession")
            task.arguments = ["-suspend"]
            try? task.run()
        }
    }

    func toggleHost() {
        if hostEnabled {
            host?.stop()
            host = nil
            hostEnabled = false
            // host kapanınca pairing altyapısı da ölür — banner ölü PIN'le açık kalmasın
            pairingPin = nil
            pairingWatchTask?.cancel()
            pairingWatchTask = nil
        } else {
            let controller = HostController()
            do {
                try controller.start(appState: self)
                host = controller
                hostEnabled = true
                hostError = nil
                hostPeerId = controller.peerId
                applyApprovalPolicy()
            } catch {
                hostError = "Host başlatılamadı: \(error.localizedDescription)"
            }
        }
    }

    private var pairingWatchTask: Task<Void, Never>?

    func togglePairing() {
        if pairingPin != nil {
            host?.endPairing()
            pairingPin = nil
            pairingWatchTask?.cancel()
            pairingWatchTask = nil
            return
        }
        guard let host else {
            hostError = "Eşleştirme için önce Paylaş açık olmalı"
            return
        }
        do {
            pairingPin = try host.beginPairing()
            startPairingPinWatch()
        } catch {
            hostError = "Eşleştirme başlatılamadı: \(error.localizedDescription)"
        }
    }

    /// PIN single-use ve 2 dk ömürlü — tüketilmiş veya süresi dolmuş PIN'in
    /// banner'da kalması kullanıcıyı yanıltır. Eşleştirme açıkken durum izlenir;
    /// geçersizleşince sessizce yenisi arm edilir, kullanıcı her zaman geçerli
    /// PIN görür. Güvenlik özellikleri korunur: her PIN hâlâ tek kullanımlık.
    private func startPairingPinWatch() {
        pairingWatchTask?.cancel()
        pairingWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, let host = self.host, self.pairingPin != nil else { return }
                let status = host.pairingPinStatus()
                guard status != .valid else { continue }
                if let fresh = try? host.beginPairing() {
                    self.pairingPin = fresh
                }
            }
        }
    }

    func pair(_ device: DiscoveredDevice, pin: String, completion: @MainActor @escaping (Bool) -> Void) {
        guard let clientHandle else {
            completion(false)
            return
        }
        pairingInProgress = true
        Task.detached { [weak self] in
            var paired = false
            var pairError: Error?
            do {
                try clientHandle.pair(ip: device.ip, port: device.port, peerId: device.peerId, pin: pin)
                paired = true
            } catch {
                pairError = error
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pairingInProgress = false
                if paired {
                    self.trustedPeerIds.insert(device.peerId)
                    self.refreshTrustedPeers()
                    completion(true)
                } else {
                    self.hostError = "Eşleştirme reddedildi: \(pairError?.localizedDescription ?? "bilinmeyen")"
                    completion(false)
                }
            }
        }
    }

    func trust(_ device: DiscoveredDevice) {
        do {
            try clientHandle?.trustPeer(device.peerId)
            trustedPeerIds.insert(device.peerId)
        } catch {
            hostError = "Güven eklenemedi: \(error.localizedDescription)"
        }
    }

    func connect(to device: DiscoveredDevice, openWindow: (String) -> Void) {
        guard let clientHandle else { return }
        guard sessionControllers[device.peerId] == nil else {
            openWindow(device.peerId)
            return
        }
        let controller = ClientSessionController(device: device, client: clientHandle)
        sessionControllers[device.peerId] = controller
        controller.start()
        openWindow(device.peerId)
    }

    /// Bağlantı kopması sonrası yeniden bağlanma — eski controller'ı kapatıp taze oturum açar.
    /// Trusted peer için pairing gerekmez; doğrudan QUIC connect yeterli.
    func reconnect(device: DiscoveredDevice) {
        sessionControllers[device.peerId]?.stop()
        sessionControllers.removeValue(forKey: device.peerId)
        guard let clientHandle else { return }
        let controller = ClientSessionController(device: device, client: clientHandle)
        sessionControllers[device.peerId] = controller
        controller.start()
    }

    /// WAN bağlantısı — peer ID ile relay üzerinden. ip placeholder "0.0.0.0"
    /// controller'a remote yolu seçtirir. Trusted peer ise pairing gerekmez.
    func connectRemote(peerId: String, openWindow: (String) -> Void) {
        let trimmed = peerId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let device = DiscoveredDevice(peerId: trimmed, name: "Uzak cihaz", ip: "0.0.0.0", port: 0)
        connect(to: device, openWindow: openWindow)
    }

    /// SECURITY.md §12 WoL — son bilinen MAC ile subnet broadcast'e Magic Packet.
    func wakeDevice(peerId: String) {
        guard let macHex = RifloHostHandle.cachedWolMac(peerId: peerId),
              let broadcast = RifloHostHandle.lanBroadcastIpv4() else { return }
        try? RifloHostHandle.sendWakeOnLan(macHex: macHex, broadcastIpv4: broadcast)
    }

    /// §5.2 QR payload — pairing banner'da QR olarak gösterilir.
    var pairingQrPayload: String? {
        guard let pin = pairingPin else { return nil }
        return host?.pairingQrPayload(pin: pin)
    }

    func disconnect(peerId: String) {
        guard let controller = sessionControllers[peerId] else { return }
        controller.stop()
        sessionControllers.removeValue(forKey: peerId)
        previewRevision += 1
    }
}

import Foundation
import Network
import Observation
import RifloCore

extension Notification.Name {
    /// Trust kaydı değiştiğinde (örn. asimetrik trust self-heal revoke'u) dizin
    /// trusted listesini tazeler — aksi halde cihaz eşleşmiş görünmeye devam eder
    /// ve dokunma pairing yerine başarısız connect dener.
    static let rifloTrustDidChange = Notification.Name("rifloTrustDidChange")
}

/// Cihazlarım: mDNS keşfi + eşleşme kayıtları + oturumlar tek yerde.
/// Arayüz yalnızca `devices` listesini ve bu sınıfın eylemlerini kullanır.
@Observable
@MainActor
public final class DeviceDirectory {
    public enum Status: Equatable {
        case starting
        case ready
        case failed(String)
    }

    public private(set) var status: Status = .starting
    public private(set) var localPeerId = ""
    public private(set) var devices: [Device] = []
    public private(set) var sessions: [String: RemoteSession] = [:]

    /// İlk mDNS browse'ın başlatıldığı an — arayüzdeki ilk-tarama penceresi
    /// sayfa yeniden yaratıldığında bile duvar saatine göre doğru kalır.
    private(set) var discoveryStartedAt: Date?

    /// Listeden gizlenecek kimlikler — Mac'te kendi host kimliği.
    public var hiddenPeerIds: Set<String> = [] {
        didSet { rebuild() }
    }

    private var client: RifloClientHandle?
    #if os(iOS)
    private let discovery = BonjourDiscovery()
    #else
    private let discovery = RifloDiscoveryService()
    #endif
    private var online: [String: DiscoveredDevice] = [:]
    private var trusted: [TrustedPeer] = []
    private var pathMonitor: NWPathMonitor?
    private let deviceName: String
    private var meta: [String: String]
    private var trustObserver: NSObjectProtocol?

    private static let metaKey = "riflo.deviceMeta"

    public init(deviceName: String) {
        self.deviceName = deviceName
        meta = UserDefaults.standard.dictionary(forKey: Self.metaKey) as? [String: String] ?? [:]
        trustObserver = NotificationCenter.default.addObserver(
            forName: .rifloTrustDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            // .main kuyruğu main thread garantisi verir — assumeIsolated task hop'suz
            MainActor.assumeIsolated { self?.refreshTrusted() }
        }
        // not: observer deinit'te kaldırılmıyor — closure weak-self tuttuğu için sızıntı
        // yaratmaz ve dizin uygulama ömrü boyunca yaşar (MainActor deinit erişim engeli)
    }

    public var pairedDevices: [Device] { devices.filter(\.isPaired) }
    public var nearbyDevices: [Device] { devices.filter { !$0.isPaired } }

    public func device(id: String) -> Device? { devices.first { $0.id == id } }

    /// Kimlik keychain'den yüklenir; ilk açılışta sistem izni sorulabildiği için
    /// ana thread'i bloklamamak adına arka planda yapılır.
    public func start() {
        guard client == nil, status == .starting else { return }
        rifloSetLanOnly(Preferences.shared.lanOnly)
        let name = deviceName
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let handle = try RifloClientHandle()
                try? handle.setDeviceName(name)
                let peerId = (try? handle.peerId) ?? ""
                await self?.didLoad(handle: handle, peerId: peerId)
            } catch {
                let message = (error as? RifloError)?.localizedMessage ?? error.localizedDescription
                await self?.didFail(message)
            }
        }
    }

    private func didLoad(handle: RifloClientHandle, peerId: String) {
        client = handle
        localPeerId = peerId
        // Trust kayıtları ready'den önce yüklenir — eşleşmiş cihazı olan kullanıcı
        // tek kareliğine bile boş-kütüphane radarını görmez.
        refreshTrusted()
        status = .ready
        #if os(iOS)
        discovery.start { [weak self] event in
            Task { @MainActor [weak self] in self?.handle(event) }
        }
        discoveryStartedAt = .now
        #else
        do {
            try discovery.start { [weak self] event in
                Task { @MainActor [weak self] in self?.handle(event) }
            }
            discoveryStartedAt = .now
        } catch {
            status = .failed(L10n.s("Yerel ağ taranamıyor. Yerel Ağ iznini kontrol edin."))
        }
        #endif
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { _ in handle.notifyNetworkChange() }
        monitor.start(queue: DispatchQueue(label: "riflo.path"))
        pathMonitor = monitor
    }

    private func didFail(_ message: String) {
        status = .failed(message)
    }

    private func handle(_ event: DiscoveryEvent) {
        switch event {
        case .found(let device):
            online[device.peerId] = device
            if let platform = device.platform { meta[device.peerId] = platform }
            UserDefaults.standard.set(meta, forKey: Self.metaKey)
        case .lost(let peerId):
            online.removeValue(forKey: peerId)
        }
        rebuild()
    }

    public func refreshTrusted() {
        trusted = client?.trustedPeers ?? []
        rebuild()
    }

    private func rebuild() {
        var result: [String: Device] = [:]
        for peer in trusted where !hiddenPeerIds.contains(peer.id) {
            result[peer.id] = Device(
                id: peer.id, name: peer.name,
                platform: DevicePlatform(txt: meta[peer.id], name: peer.name),
                lanAddress: nil, isPaired: true,
                pairedAt: peer.pairedAt, lastUsed: peer.lastUsed,
                canWake: RifloHostHandle.cachedWolMac(peerId: peer.id) != nil
            )
        }
        for (id, found) in online where !hiddenPeerIds.contains(id) && id != localPeerId {
            let address = found.ip.isEmpty ? nil : Device.LanAddress(ip: found.ip, port: found.port)
            if var existing = result[id] {
                existing.lanAddress = address
                if !found.name.isEmpty { existing.name = found.name }
                existing.platform = DevicePlatform(txt: found.platform ?? meta[id], name: existing.name)
                result[id] = existing
            } else {
                result[id] = Device(
                    id: id, name: found.name,
                    platform: DevicePlatform(txt: found.platform, name: found.name),
                    lanAddress: address, isPaired: false,
                    pairedAt: nil, lastUsed: nil, canWake: found.macHex != nil
                )
            }
        }
        #if DEBUG
        for device in demo { result[device.id] = device }
        #endif
        // iPhone/iPad kontrol edilemez (Apple dışarıdan girdi enjeksiyonuna izin vermez):
        // eski ortak güven listesinden gelen kayıtlar bağlanılabilir gibi görünmesin
        result = result.filter { $0.value.platform != .iphone && $0.value.platform != .ipad }
        devices = result.values.sorted { lhs, rhs in
            if lhs.isPaired != rhs.isPaired { return lhs.isPaired }
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline }
            if lhs.lastUsed != rhs.lastUsed { return (lhs.lastUsed ?? .distantPast) > (rhs.lastUsed ?? .distantPast) }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    #if DEBUG
    private var demo: [Device] = []

    /// Yalnızca DEBUG: ekran görüntüsü ve tasarım incelemesi için örnek cihazlar.
    public func loadDemoDevices() {
        func device(_ id: String, _ name: String, _ platform: DevicePlatform, online: Bool, minutes: Double) -> Device {
            Device(id: String(repeating: id, count: 64), name: name, platform: platform,
                   lanAddress: online ? .init(ip: "192.168.1.20", port: 1) : nil, isPaired: true,
                   pairedAt: .now.addingTimeInterval(-86_400 * 7), lastUsed: .now.addingTimeInterval(-minutes * 60), canWake: !online)
        }
        demo = [
            device("a", "Stüdyo Mac mini", .mac, online: true, minutes: 12),
            device("b", "MacBook Pro", .mac, online: true, minutes: 90),
            device("c", "Oyun PC'si", .windows, online: false, minutes: 60 * 26),
            device("d", "Ofis iMac", .mac, online: false, minutes: 60 * 24 * 4)
        ]
        rebuild()
    }
    #endif

    // MARK: Eylemler

    public enum PairError: LocalizedError {
        case notReady, rejected(String)
        public var errorDescription: String? {
            switch self {
            case .notReady: L10n.s("Riflo henüz hazır değil.")
            case .rejected(let message): message
            }
        }
    }

    /// Karşı cihazın ekranındaki 6 haneli kodla eşleşir.
    public func pair(_ device: Device, pin: String) async throws {
        guard let client else { throw PairError.notReady }
        let target = device.connectTarget
        do {
            try await Task.detached(priority: .userInitiated) {
                do {
                    try client.pair(ip: target.ip, port: target.port, peerId: target.peerId, pin: pin)
                } catch where target.ip != "0.0.0.0" && !Self.isWrongCode(error) {
                    // yerel adres (QR'dan) bu ağdan erişilemiyor: internet yolu
                    try client.pair(ip: "0.0.0.0", port: 0, peerId: target.peerId, pin: pin)
                }
            }.value
        } catch {
            throw PairError.rejected(Self.pairMessage(error))
        }
        refreshTrusted()
    }

    /// QR kodu: `riflo://pair?v=1&id=…&pin=…&ip=…&port=…`
    public func pair(qr text: String) async throws -> Device {
        guard let components = URLComponents(string: text), components.scheme == "riflo", components.host == "pair" else {
            throw PairError.rejected(L10n.s("Bu bir Riflo eşleştirme kodu değil."))
        }
        let items = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard items["v"] == "1", let id = items["id"], !id.isEmpty, let pin = items["pin"], pin.count == 6 else {
            throw PairError.rejected(L10n.s("Eşleştirme kodu geçersiz veya eski."))
        }
        let address = items["ip"].flatMap { ip in items["port"].flatMap(UInt16.init).map { Device.LanAddress(ip: ip, port: $0) } }
        let device = self.device(id: id) ?? Device(
            id: id, name: "", platform: .unknown, lanAddress: address,
            isPaired: false, pairedAt: nil, lastUsed: nil, canWake: false
        )
        try await pair(device, pin: pin)
        return self.device(id: id) ?? device
    }

    nonisolated static func isWrongCode(_ error: Error) -> Bool {
        let text = "\(error)".lowercased()
        // yanlış kodda host bağlantıyı kapatır: kullanıcıya "kapatıldı" değil sebebi söylenir
        return text.contains("pin") || text.contains("reject") || text.contains("auth") || text.contains("closed") || text.contains("kapat")
    }

    private static func pairMessage(_ error: Error) -> String {
        let text = "\(error)".lowercased()
        if isWrongCode(error) {
            return L10n.s("Kod yanlış veya süresi dolmuş. Karşı cihazdaki güncel kodu girin.")
        }
        if text.contains("timeout") || text.contains("unreachable") || text.contains("connect") {
            return L10n.s("Cihaza ulaşılamadı. Aynı ağda ve Riflo'nun açık olduğundan emin olun.")
        }
        return (error as? RifloError)?.localizedMessage ?? L10n.s("Eşleştirme başarısız oldu.")
    }

    public func forget(_ device: Device) {
        try? client?.revokePeer(device.id)
        sessions[device.id]?.disconnect()
        refreshTrusted()
    }

    /// Paket gittiyse true. MAC veya yayın adresi yoksa false; çağıran bunu söyler.
    @discardableResult
    public func wake(_ device: Device) -> Bool {
        guard let mac = RifloHostHandle.cachedWolMac(peerId: device.id),
              let broadcast = RifloHostHandle.lanBroadcastIpv4() else { return false }
        do {
            try RifloHostHandle.sendWakeOnLan(macHex: mac, broadcastIpv4: broadcast)
            return true
        } catch {
            return false
        }
    }

    /// Bu cihaz için açık oturumu döndürür ya da yenisini başlatır.
    @discardableResult
    public func connect(_ device: Device) -> RemoteSession? {
        if let existing = sessions[device.id], existing.isAlive { return existing }
        guard let client else { return nil }
        let session = RemoteSession(device: device, client: client) { [weak self] id in
            self?.sessions.removeValue(forKey: id)
            self?.refreshTrusted()
        }
        sessions[device.id] = session
        session.start()
        return session
    }

    /// Başka ağdaki cihazla kimlik + ekrandaki kodla eşleşip bağlanır.
    public func pairRemote(peerId: String, pin: String) async throws -> RemoteSession? {
        let id = peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let device = self.device(id: id) ?? Device(
            id: id, name: "", platform: .unknown, lanAddress: nil,
            isPaired: false, pairedAt: nil, lastUsed: nil, canWake: false
        )
        try await pair(device, pin: pin)
        return connect(self.device(id: id) ?? device)
    }

    /// Kimliği bilinen ama listede olmayan cihaz (ör. internetten kimlikle bağlanma).
    @discardableResult
    public func connect(peerId: String) -> RemoteSession? {
        let trimmed = peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let device = self.device(id: trimmed) ?? Device(
            id: trimmed, name: "", platform: .unknown, lanAddress: nil,
            isPaired: false, pairedAt: nil, lastUsed: nil, canWake: false
        )
        return connect(device)
    }
}

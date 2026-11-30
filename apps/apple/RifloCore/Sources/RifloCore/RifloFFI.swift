import CRiflo
import Foundation

public enum RifloError: Error, Sendable {
    case invalidArgument
    case internalError
    case networkError
    case closed
    /// Host bu cihazı trusted olarak tanımıyor — asimetrik trust: client host'u
    /// trusted sanıyordu ama host unutmuş (reinstall/keychain wipe). Client stale
    /// trust kaydını düşürüp yeniden eşleştirme akışı açmalı.
    case untrustedByHost
    case approvalNotGranted
    case unknown(Int32)
    case operationFailed(String)

    init(status: Int32) {
        switch status {
        case -1: self = .invalidArgument
        case -2: self = .internalError
        case -3: self = .networkError
        case -4: self = .closed
        case -10: self = .untrustedByHost
        case -11: self = .approvalNotGranted
        default: self = .unknown(status)
        }
    }
}

extension RifloError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .invalidArgument: return "invalidArgument"
        case .internalError: return "internalError"
        case .networkError: return "networkError"
        case .closed: return "closed"
        case .untrustedByHost: return "untrustedByHost"
        case .approvalNotGranted: return "approvalNotGranted"
        case .unknown(let code): return "unknown(\(code))"
        case .operationFailed(let msg): return "operationFailed(\(msg))"
        }
    }

    /// Kullanıcıya gösterilen hata metni — teknik enum adları ve
    /// "The operation couldn't be completed" yerine durumu açıklayan Türkçe.
    public var userFacingMessage: String {
        switch self {
        case .invalidArgument: return "Geçersiz bağlantı bilgisi — cihaz kimliğini kontrol edin"
        case .internalError: return "Cihaz kimliği geçersiz veya ağda çözümlenemedi"
        case .networkError: return "Cihaza ulaşılamadı — çevrimdışı olabilir veya ağ bağlantınızı kontrol edin"
        case .closed: return "Bağlantı karşı tarafça kapatıldı"
        case .untrustedByHost: return "Karşı cihaz bu cihazı tanımıyor — yeniden eşleştirme gerekli. Eşleştirme kaydı temizlendi; cihaza dokunup yeni kod ile tekrar eşleştirin."
        case .approvalNotGranted: return "Karşı cihaz bağlantıyı onaylamadı."
        case .unknown(let code): return "Beklenmeyen hata (kod \(code))"
        case .operationFailed(let msg): return msg
        }
    }
}

func require(_ status: Int32) throws {
    if status != 0 { throw RifloError(status: status) }
}

public struct DiscoveredDevice: Sendable, Identifiable, Equatable {
    public let peerId: String
    public let name: String
    public let ip: String
    public let port: UInt16
    /// WoL için mDNS TXT'den öğrenilen MAC — ilan edilmediyse nil.
    public let macHex: String?
    /// mDNS TXT `os` alanı: "macos", "windows", "ios" — eski host'larda nil.
    public let platform: String?
    public var id: String { peerId }

    public init(peerId: String, name: String, ip: String, port: UInt16, macHex: String? = nil, platform: String? = nil) {
        self.peerId = peerId
        self.name = name
        self.ip = ip
        self.port = port
        self.macHex = macHex
        self.platform = platform
    }
}

public struct SessionTelemetry: Sendable {
    public var rttMicros: UInt32?
    public var lossPermille: UInt32
}

public enum InputEvent: Sendable {
    case key(usageId: UInt32, down: Bool)
    case mouseMoveAbsolute(x: Int32, y: Int32)
    case mouseMoveRelative(dx: Int32, dy: Int32)
    case mouseButton(button: UInt8, down: Bool)
    case scroll(dx: Int16, dy: Int16)
    case cursorPosition(x: Int32, y: Int32)
    case cursorShape(hash: UInt64)
}

public final class RifloRuntime: @unchecked Sendable {
    public static let shared = RifloRuntime()
    private init() {
        riflo_init()
    }
}

/// SECURITY.md §7: yalnızca yerel ağ politikası — relay/holepunching kapanır.
/// Host/client create edilmeden ÖNCE çağrılmalı.
public func rifloSetLanOnly(_ lanOnly: Bool) {
    riflo_set_lan_only(lanOnly ? 1 : 0)
}

final class ApprovalHandlerBox: @unchecked Sendable {
    let handler: @Sendable (String, UInt32) -> Void
    init(_ handler: @escaping @Sendable (String, UInt32) -> Void) { self.handler = handler }
}

/// SECURITY.md §6: kullanıcı trusted listesinde cihaz adı ve zamanları görebilmeli.
/// FFI list: peer ID, name, pairing time, last use, and unattended permission.
public struct TrustedPeer: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let pairedAt: Date?
    public let lastUsed: Date?
    public let allowsWithoutApproval: Bool

    static func parse(line: String) -> TrustedPeer? {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard let hex = fields.first, !hex.isEmpty else { return nil }
        let paired = fields.count > 2 ? TimeInterval(fields[2]) : nil
        let used = fields.count > 3 ? TimeInterval(fields[3]) : nil
        return TrustedPeer(
            id: hex,
            name: fields.count > 1 ? fields[1] : "",
            pairedAt: paired.map { Date(timeIntervalSince1970: $0) },
            lastUsed: used.map { Date(timeIntervalSince1970: $0) },
            allowsWithoutApproval: fields.count > 4 && fields[4] == "1"
        )
    }

    static func parseList(_ text: String) -> [TrustedPeer] {
        text.split(separator: "\n").compactMap { parse(line: String($0)) }
    }
}

public final class RifloHostHandle: @unchecked Sendable {
    var handle: OpaquePointer?
    private var approvalHandlerOpaque: UnsafeMutableRawPointer?

    /// Ağ değişiminde çağrılmalı — iroh connection migration'ı tetikler.
    public func notifyNetworkChange() {
        guard let handle else { return }
        _ = riflo_host_network_change(handle)
    }

    /// Birincil UDP portu — QR pairing payload'unun LAN uç adresi için.
    public var primaryPort: UInt16 {
        guard let handle else { return 0 }
        return riflo_host_port(handle)
    }

    public init(requiringApproval: Bool = false) throws {
        _ = RifloRuntime.shared
        var host: OpaquePointer?
        try require(requiringApproval ? riflo_host_create_with_approval(&host) : riflo_host_create(&host))
        self.handle = host
    }

    public var peerId: String {
        get throws {
            var buffer = [CChar](repeating: 0, count: 65)
            try require(riflo_host_peer_id(handle, &buffer, 65))
            return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    public var udpPort: UInt16 {
        get throws {
            var port: UInt16 = 0
            try require(riflo_host_udp_port(handle, &port))
            return port
        }
    }

    public func trustPeer(_ peerId: String) throws {
        try peerId.withCString { cstr in
            try require(riflo_host_trust_peer(handle, cstr))
        }
    }

    public func revokePeer(_ peerId: String) throws {
        try peerId.withCString { cstr in
            try require(riflo_host_revoke_peer(handle, cstr))
        }
    }

    public var trustedPeerIds: [String] {
        var buffer = [CChar](repeating: 0, count: 65_536)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            riflo_host_trusted_peers(handle, ptr.baseAddress, ptr.count)
        }
        guard written >= 0 else { return [] }
        // FFI satırları "hex\tname\tpaired\tlastused" formatında — id yalnızca ilk alan
        return String(cString: buffer).split(separator: "\n").map { line in
            String(line.split(separator: "\t").first ?? "")
        }
    }

    public var trustedPeers: [TrustedPeer] {
        var buffer = [CChar](repeating: 0, count: 65_536)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            riflo_host_trusted_peers(handle, ptr.baseAddress, ptr.count)
        }
        guard written >= 0 else { return [] }
        return TrustedPeer.parseList(String(cString: buffer))
    }

    public func setDeviceName(_ name: String) throws {
        try name.withCString { cstr in
            try require(riflo_host_set_device_name(handle, cstr))
        }
    }

    /// SECURITY.md §7 acil kesme — tüm aktif oturumları sonlandırır.
    @discardableResult
    public func terminateAllSessions() -> Int {
        Int(riflo_host_terminate_all_sessions(handle))
    }

    /// Yalnızca verilen cihazın oturumunu kapatır — diğer bağlı cihazlar etkilenmez.
    @discardableResult
    public func terminatePeer(_ peerId: String) -> Int {
        Int(riflo_host_terminate_peer(handle, peerId))
    }

    /// Oturum göstergesi için canlı oturum sayısı.
    public var activeSessionCount: Int {
        Int(riflo_host_active_session_count(handle))
    }

    /// SECURITY.md §7: her bağlantıda kullanıcı onayı politikası.
    public func setRequireApproval(_ require: Bool) {
        _ = riflo_host_set_require_approval(handle, require ? 1 : 0)
    }

    public func setPeerUnattended(_ peerId: String, enabled: Bool) throws {
        try peerId.withCString { try require(riflo_host_set_peer_unattended(handle, $0, enabled ? 1 : 0)) }
    }

    /// Onay isteği callback'i — peer hex ve request id ile çağrılır, karar resolveApproval ile döner.
    public func setApprovalHandler(_ handler: @escaping @Sendable (String, UInt32) -> Void) {
        let box = Unmanaged.passRetained(ApprovalHandlerBox(handler)).toOpaque()
        riflo_host_set_approval_callback(handle, { userData, peerHex, requestId in
            guard let userData, let peerHex else { return }
            let box = Unmanaged<ApprovalHandlerBox>.fromOpaque(userData).takeUnretainedValue()
            box.handler(String(cString: peerHex), requestId)
        }, box)
        // FFI kaydı yenisiyle değiştirildi; eski context artık dengeli serbest kalır.
        releaseApprovalHandler(except: box)
        approvalHandlerOpaque = box
    }

    private func releaseApprovalHandler(except current: UnsafeMutableRawPointer? = nil) {
        guard let opaque = approvalHandlerOpaque, opaque != current else { return }
        approvalHandlerOpaque = nil
        Unmanaged<ApprovalHandlerBox>.fromOpaque(opaque).release()
    }

    /// Endpoint+mDNS'i hemen kapatır ve bloklu accept'i hata ile uyandırır.
    /// FFI shutdown döndüğünde approval task'leri join edilmiştir; context burada dengeli salınır.
    public func shutdown() {
        guard let handle else { return }
        _ = riflo_host_shutdown(handle)
        _ = riflo_host_set_approval_callback(handle, nil, nil)
        releaseApprovalHandler()
    }

    public func resolveApproval(_ requestId: UInt32, approved: Bool) {
        _ = riflo_host_resolve_approval(handle, requestId, approved ? 1 : 0)
    }

    public func beginPairing(ttl: UInt64 = 120) throws -> String {
        var buffer = [CChar](repeating: 0, count: 7)
        let status = buffer.withUnsafeMutableBufferPointer { ptr in
            riflo_host_pairing_begin(handle, ttl, ptr.baseAddress)
        }
        try require(status)
        return String(cString: buffer)
    }

    public func endPairing() {
        riflo_host_pairing_end(handle)
    }

    public enum PairingPinStatus: Int32, Sendable {
        case disarmed = 0
        case valid = 1
        case expired = 2
        case usedUp = 3
        case exhausted = 4
    }

    /// PIN tek kullanımlık ve kısa ömürlü — banner açıkken bayat PIN göstermemek
    /// için durum sorgusu. Süresi dolan veya kullanılmış kod yenilenir; kilitli
    /// pencere süre dolmadan yeni kod üretmez.
    public func pairingPinStatus() -> PairingPinStatus {
        PairingPinStatus(rawValue: riflo_host_pairing_status(handle)) ?? .disarmed
    }

    public func advertise(deviceName: String) throws {
        // WoL §12: primary ethernet MAC'i mDNS TXT'de ilan edilir —
        // client'lar çevrimdışı cihazı uyandırabilmek için önbeller.
        let macHex = Self.primaryEthernetMacHex()
        try deviceName.withCString { cstr in
            if let macHex {
                try macHex.withCString { macCstr in
                    try require(riflo_host_advertise(handle, cstr, macCstr))
                }
            } else {
                try require(riflo_host_advertise(handle, cstr, nil))
            }
        }
    }

    /// en0/en1 üzerinden AF_LINK MAC — hex 12 karakter, bulunamazsa nil.
    private static func primaryEthernetMacHex() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = current {
            let name = String(cString: ifa.pointee.ifa_name)
            if (name == "en0" || name == "en1"), let addr = ifa.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK) {
                let data = addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee }
                let macLength = Int(data.sdl_alen)
                guard macLength == 6 else { return nil }
                let bytes = withUnsafeBytes(of: data.sdl_data) { raw -> [UInt8] in
                    let start = Int(data.sdl_nlen)
                    return Array(raw[start..<start + 6])
                }
                return bytes.map { String(format: "%02x", $0) }.joined()
            }
            current = ifa.pointee.ifa_next
        }
        return nil
    }

    /// Client'ın kendi LAN subnet broadcast'i — en0/en1 IPv4+netmask'ten hesaplanır.
    /// WoL paketi uykudaki cihazla aynı L2 segmente gönderilmelidir.
    public static func lanBroadcastIpv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = current {
            let name = String(cString: ifa.pointee.ifa_name)
            if (name == "en0" || name == "en1"), let addr = ifa.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET), let netmask = ifa.pointee.ifa_netmask {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                var mask = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let hostRc = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                let maskRc = getnameinfo(netmask, socklen_t(netmask.pointee.sa_len), &mask, socklen_t(mask.count), nil, 0, NI_NUMERICHOST)
                if hostRc == 0 && maskRc == 0 {
                    let ipParts = String(cString: host).split(separator: ".").compactMap { UInt32($0) }
                    let maskParts = String(cString: mask).split(separator: ".").compactMap { UInt32($0) }
                    if ipParts.count == 4 && maskParts.count == 4 {
                        let broadcast = zip(ipParts, maskParts).map { ($0 & $1) | (~$1 & 0xff) }
                        return broadcast.map(String.init).joined(separator: ".")
                    }
                }
            }
            current = ifa.pointee.ifa_next
        }
        return nil
    }

    /// peerId→MAC önbelleği — discovery her görüşte tazeler; cihaz çevrimdışıyken bile
    /// son bilinen MAC ile WoL gönderilebilir. Anahtar alanı dar, hassas veri değil.
    public static func cacheWolMac(peerId: String, macHex: String) {
        UserDefaults.standard.set(macHex, forKey: "riflo-wol-mac-\(peerId)")
    }

    public static func cachedWolMac(peerId: String) -> String? {
        UserDefaults.standard.string(forKey: "riflo-wol-mac-\(peerId)")
    }

    /// SECURITY.md §12: subnet broadcast'e Magic Packet — dönüş yalnızca "paket gönderildi".
    public static func sendWakeOnLan(macHex: String, broadcastIpv4: String) throws {
        try macHex.withCString { macCstr in
            try broadcastIpv4.withCString { bcastCstr in
                try require(riflo_wol_send(macCstr, bcastCstr))
            }
        }
    }

    deinit {
        if let handle { riflo_host_destroy(handle) }
        releaseApprovalHandler()
    }
}

public final class RifloClientHandle: @unchecked Sendable {
    var handle: OpaquePointer?

    /// Ağ değişiminde çağrılmalı — iroh connection migration'ı tetikler.
    /// Çoğu sistemde otomatik algılanır; mobil platformlarda NWPathMonitor ile beslenmeli.
    public func notifyNetworkChange() {
        guard let handle else { return }
        _ = riflo_client_network_change(handle)
    }

    public init() throws {
        _ = RifloRuntime.shared
        var client: OpaquePointer?
        try require(riflo_client_create(&client))
        self.handle = client
    }

    public var peerId: String {
        get throws {
            var buffer = [CChar](repeating: 0, count: 65)
            try require(riflo_client_peer_id(handle, &buffer, 65))
            return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    public func trustPeer(_ peerId: String) throws {
        try peerId.withCString { cstr in
            try require(riflo_client_trust_peer(handle, cstr))
        }
    }

    public func revokePeer(_ peerId: String) throws {
        try peerId.withCString { cstr in
            try require(riflo_client_revoke_peer(handle, cstr))
        }
    }

    public var trustedPeerIds: [String] {
        var buffer = [CChar](repeating: 0, count: 65_536)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            riflo_client_trusted_peers(handle, ptr.baseAddress, ptr.count)
        }
        guard written >= 0 else { return [] }
        // FFI satırları "hex\tname\tpaired\tlastused" formatında — id yalnızca ilk alan
        return String(cString: buffer).split(separator: "\n").map { line in
            String(line.split(separator: "\t").first ?? "")
        }
    }

    public var trustedPeers: [TrustedPeer] {
        var buffer = [CChar](repeating: 0, count: 65_536)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            riflo_client_trusted_peers(handle, ptr.baseAddress, ptr.count)
        }
        guard written >= 0 else { return [] }
        return TrustedPeer.parseList(String(cString: buffer))
    }

    public func setDeviceName(_ name: String) throws {
        try name.withCString { cstr in
            try require(riflo_client_set_device_name(handle, cstr))
        }
    }

    public func pair(ip: String, port: UInt16, peerId: String, pin: String) throws {
        try ip.withCString { ipC in
            try peerId.withCString { peerC in
                try pin.withCString { pinC in
                    try require(riflo_client_pair(handle, ipC, port, peerC, pinC))
                }
            }
        }
    }

    deinit {
        if let handle { riflo_client_destroy(handle) }
    }
}

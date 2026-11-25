import CRiflo
import Foundation

public enum RifloError: Error, Sendable {
    case invalidArgument
    case internalError
    case networkError
    case closed
    case unknown(Int32)
    case operationFailed(String)

    init(status: Int32) {
        switch status {
        case -1: self = .invalidArgument
        case -2: self = .internalError
        case -3: self = .networkError
        case -4: self = .closed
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
        case .unknown(let code): return "unknown(\(code))"
        case .operationFailed(let msg): return "operationFailed(\(msg))"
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
    public var id: String { peerId }

    public init(peerId: String, name: String, ip: String, port: UInt16) {
        self.peerId = peerId
        self.name = name
        self.ip = ip
        self.port = port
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
/// FFI liste formatı: hex<TAB>name<TAB>paired_at<TAB>last_used (eski kayıtlar hex-only).
public struct TrustedPeer: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let pairedAt: Date?
    public let lastUsed: Date?

    static func parse(line: String) -> TrustedPeer? {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard let hex = fields.first, !hex.isEmpty else { return nil }
        let paired = fields.count > 2 ? TimeInterval(fields[2]) : nil
        let used = fields.count > 3 ? TimeInterval(fields[3]) : nil
        return TrustedPeer(
            id: hex,
            name: fields.count > 1 ? fields[1] : "",
            pairedAt: paired.map { Date(timeIntervalSince1970: $0) },
            lastUsed: used.map { Date(timeIntervalSince1970: $0) }
        )
    }

    static func parseList(_ text: String) -> [TrustedPeer] {
        text.split(separator: "\n").compactMap { parse(line: String($0)) }
    }
}

public final class RifloHostHandle: @unchecked Sendable {
    var handle: OpaquePointer?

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

    public init() throws {
        _ = RifloRuntime.shared
        var host: OpaquePointer?
        try require(riflo_host_create(&host))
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
        return String(cString: buffer).split(separator: "\n").map(String.init)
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

    /// Oturum göstergesi için canlı oturum sayısı.
    public var activeSessionCount: Int {
        Int(riflo_host_active_session_count(handle))
    }

    /// SECURITY.md §7: her bağlantıda kullanıcı onayı politikası.
    public func setRequireApproval(_ require: Bool) {
        _ = riflo_host_set_require_approval(handle, require ? 1 : 0)
    }

    /// Onay isteği callback'i — peer hex ve request id ile çağrılır, karar resolveApproval ile döner.
    public func setApprovalHandler(_ handler: @escaping @Sendable (String, UInt32) -> Void) {
        let box = Unmanaged.passRetained(ApprovalHandlerBox(handler)).toOpaque()
        riflo_host_set_approval_callback(handle, { userData, peerHex, requestId in
            guard let userData, let peerHex else { return }
            let box = Unmanaged<ApprovalHandlerBox>.fromOpaque(userData).takeUnretainedValue()
            box.handler(String(cString: peerHex), requestId)
        }, box)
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

    public func advertise(deviceName: String) throws {
        try deviceName.withCString { cstr in
            try require(riflo_host_advertise(handle, cstr))
        }
    }

    deinit {
        if let handle { riflo_host_destroy(handle) }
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
        return String(cString: buffer).split(separator: "\n").map(String.init)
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

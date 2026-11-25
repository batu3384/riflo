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

public final class RifloHostHandle: @unchecked Sendable {
    var handle: OpaquePointer?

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

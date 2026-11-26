import CRiflo
import Foundation

final class DiscoveryContext {
    var onEvent: (DiscoveryEvent) -> Void = { _ in }
}

public enum DiscoveryEvent: Sendable {
    case found(DiscoveredDevice)
    case lost(peerId: String)
}

private let discoveredCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UInt16, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { userData, peerId, name, ip, port, mac, platform in
    guard let userData, let peerId else { return }
    let context = Unmanaged<DiscoveryContext>.fromOpaque(userData).takeUnretainedValue()
    let id = String(cString: peerId)
    let ipString = ip.map { String(cString: $0) } ?? ""
    if ipString.isEmpty && port == 0 {
        context.onEvent(.lost(peerId: id))
        return
    }
    let device = DiscoveredDevice(
        peerId: id,
        name: name.map { String(cString: $0) } ?? "",
        ip: ipString,
        port: port,
        macHex: mac.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 },
        platform: platform.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    )
    context.onEvent(.found(device))
}

public final class RifloDiscoveryService {
    private var handle: OpaquePointer?
    private var context: UnsafeMutableRawPointer?

    public init() {
        _ = RifloRuntime.shared
    }

    public func start(onEvent: @escaping (DiscoveryEvent) -> Void) throws {
        stop()
        let context = DiscoveryContext()
        context.onEvent = { event in
            // WoL için son bilinen MAC'i önbellekle — cihaz çevrimdışıyken de erişilir
            if case .found(let device) = event, let macHex = device.macHex {
                RifloHostHandle.cacheWolMac(peerId: device.peerId, macHex: macHex)
            }
            onEvent(event)
        }
        let opaque = Unmanaged.passRetained(context).toOpaque()
        var discovery: OpaquePointer?
        let status = riflo_discovery_start(discoveredCallback, opaque, &discovery)
        if status != 0 {
            Unmanaged<DiscoveryContext>.fromOpaque(opaque).release()
            throw RifloError(status: status)
        }
        self.handle = discovery
        self.context = opaque
    }

    public func stop() {
        if let handle {
            riflo_discovery_stop(handle)
            self.handle = nil
        }
        if let context {
            Unmanaged<DiscoveryContext>.fromOpaque(context).release()
            self.context = nil
        }
    }

    deinit {
        stop()
    }
}

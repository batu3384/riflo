import CRiflo
import Foundation

final class DiscoveryContext {
    var onDevice: (DiscoveredDevice) -> Void = { _ in }
}

private let discoveredCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UInt16, UnsafePointer<CChar>?) -> Void = { userData, peerId, name, ip, port, mac in
    guard let userData, let peerId else { return }
    let context = Unmanaged<DiscoveryContext>.fromOpaque(userData).takeUnretainedValue()
    let device = DiscoveredDevice(
        peerId: String(cString: peerId),
        name: name.map { String(cString: $0) } ?? "",
        ip: ip.map { String(cString: $0) } ?? "",
        port: port,
        macHex: mac.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    )
    context.onDevice(device)
}

public final class RifloDiscoveryService {
    private var handle: OpaquePointer?
    private var context: UnsafeMutableRawPointer?

    public init() {
        _ = RifloRuntime.shared
    }

    public func start(onDevice: @escaping (DiscoveredDevice) -> Void) throws {
        stop()
        let context = DiscoveryContext()
        context.onDevice = { device in
            // WoL için son bilinen MAC'i önbellekle — cihaz çevrimdışıyken de erişilir
            if let macHex = device.macHex {
                RifloHostHandle.cacheWolMac(peerId: device.peerId, macHex: macHex)
            }
            onDevice(device)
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

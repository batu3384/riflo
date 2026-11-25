import Foundation
import Observation
import RifloCore

@Observable
@MainActor
final class AppState {
    var hostEnabled = false
    var hostError: String?
    var devices: [DiscoveredDevice] = []
    var trustedPeerIds: Set<String> = []
    var sessionControllers: [String: ClientSessionController] = [:]
    var hostPeerId: String = ""
    var clientPeerId: String = ""

    var menuBarIcon: String {
        hostEnabled ? "display.trianglebadge.exclamationmark" : "display"
    }

    private(set) var host: HostController?
    private let discovery = RifloDiscoveryService()
    private var clientHandle: RifloClientHandle?
    private var discoveryStarted = false

    func startDiscoveryIfNeeded() {
        guard !discoveryStarted else { return }
        discoveryStarted = true
        do {
            clientHandle = try RifloClientHandle()
            clientPeerId = (try? clientHandle?.peerId) ?? ""
            try discovery.start { [weak self] device in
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
            hostError = "Keşif başlatılamadı: \(error.localizedDescription)"
        }
    }

    func toggleHost() {
        if hostEnabled {
            host?.stop()
            host = nil
            hostEnabled = false
        } else {
            let controller = HostController()
            do {
                try controller.start(appState: self)
                host = controller
                hostEnabled = true
                hostError = nil
                hostPeerId = controller.peerId
            } catch {
                hostError = "Host başlatılamadı: \(error.localizedDescription)"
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

    func disconnect(peerId: String) {
        sessionControllers[peerId]?.stop()
        sessionControllers.removeValue(forKey: peerId)
    }
}

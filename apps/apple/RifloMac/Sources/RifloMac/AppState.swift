import Foundation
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
            // pairing isteğinde host'a ilan edilir — spec: kullanıcı cihaz adını görebilmeli
            try? clientHandle?.setDeviceName(Host.current().localizedName ?? "Riflo Mac")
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

    /// Bu Mac'e bağlanabilen trusted client'lar — keychain-backed store'dan okunur.
    /// Host kapalıyken de görüntülenebilmesi için host handle yoksa liste boş döner
    /// (host trust kayıtları yalnızca host başlatıldığında yüklenir).
    func refreshTrustedPeers() {
        guard let host else { return }
        trustedPeerIds = Set(host.handleTrustedPeerIds)
        trustedPeers = host.handleTrustedPeers
    }

    func revokeTrustedPeer(_ peerId: String) {
        guard let host else { return }
        do {
            try host.revokePeer(peerId)
            trustedPeerIds.remove(peerId)
        } catch {
            hostError = "Peer silinemedi: \(error.localizedDescription)"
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

    func togglePairing() {
        if pairingPin != nil {
            host?.endPairing()
            pairingPin = nil
            return
        }
        guard let host else {
            hostError = "Eşleştirme için önce Paylaş açık olmalı"
            return
        }
        do {
            pairingPin = try host.beginPairing()
        } catch {
            hostError = "Eşleştirme başlatılamadı: \(error.localizedDescription)"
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

    func disconnect(peerId: String) {
        sessionControllers[peerId]?.stop()
        sessionControllers.removeValue(forKey: peerId)
    }
}

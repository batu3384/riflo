#if DEBUG
import Foundation
import RifloCore
import RifloKit

/// Yalnızca DEBUG: E2E/UI testlerinin tetiklediği akışlar. Ürün ekranlarında test kodu yok.
@MainActor
enum DebugAutomation {
    static func run(model: AppModel) {
        let arguments = Set(CommandLine.arguments)
        let host = model.host
        let directory = model.directory

        if arguments.contains("-uitest-demo") { directory.loadDemoDevices() }
        // -uitest-hostmode: host + onay politikası + eşleştirme; kod /tmp/riflo-app-pin'e yazılır
        if arguments.contains("-uitest-hostmode") {
            Preferences.shared.requireApproval = !arguments.contains("-uitest-noapproval")
            host.setEnabled(true)
            host.applyApprovalPolicy()
            host.beginPairing()
            if let code = host.pairingCode {
                try? code.write(toFile: "/tmp/riflo-app-pin", atomically: true, encoding: .utf8)
            }
        }
        // -uitest-autoapprove: bekleyen onayları kabul eder (onay zincirini tıklamasız doğrular)
        if arguments.contains("-uitest-autoapprove") {
            Task {
                while true {
                    try? await Task.sleep(for: .milliseconds(500))
                    if host.pendingApproval != nil { host.resolveApproval(true) }
                }
            }
        }
        // -uitest-autoconnect: ilk bulunan cihazla /tmp/riflo-test-pin ile eşleşip bağlanır
        // (-uitest-remoteconnect ile internet yolu, 0.0.0.0)
        if arguments.contains("-uitest-autoconnect") {
            Task {
                for _ in 0..<80 {
                    if let device = Self.hasTestPeer ? Self.target(in: directory) : directory.nearbyDevices.first(where: \.isOnline) ?? directory.pairedDevices.first(where: \.isOnline),
                       let pin = try? String(contentsOfFile: "/tmp/riflo-test-pin", encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines), pin.count == 6 {
                        if !device.isPaired { try? await directory.pair(device, pin: pin) }
                        let session = arguments.contains("-uitest-remoteconnect")
                            ? directory.connect(peerId: device.id)
                            : directory.device(id: device.id).flatMap { directory.connect($0) }
                        if let session { open(session) }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        // -uitest-remotepair: harness'la yalnızca kimlik + kodla (internet yolu) eşleşip bağlanır
        if arguments.contains("-uitest-remotepair") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard let id = try? String(contentsOfFile: "/tmp/riflo-test-peer", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                      let pin = try? String(contentsOfFile: "/tmp/riflo-test-pin", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                do {
                    if let session = try await directory.pairRemote(peerId: id, pin: pin) { open(session) }
                } catch {
                    FileHandle.standardError.write(Data("remotepair hatası: \(error)\n".utf8))
                }
            }
        }
        // -uitest-badconnect: erişilemeyen cihaza bağlanma hata akışı
        if arguments.contains("-uitest-badconnect") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                if let session = directory.connect(peerId: String(repeating: "ab", count: 32)) { open(session) }
            }
        }
    }

    private static func open(_ session: RemoteSession) {
        NotificationCenter.default.post(name: .rifloOpenSession, object: session.id)
    }

    /// Harness kimliği yazılmışsa yalnızca ona bağlan; ağdaki gerçek Mac'e düşme.
    private static var hasTestPeer: Bool { FileManager.default.fileExists(atPath: "/tmp/riflo-test-peer") }

    /// Ağda birden çok Riflo olabilir; test harness'ı kimliğini /tmp/riflo-test-peer'e yazar.
    private static func target(in directory: DeviceDirectory) -> Device? {
        guard let id = try? String(contentsOfFile: "/tmp/riflo-test-peer", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return directory.device(id: id).flatMap { $0.isOnline ? $0 : nil }
    }
}
#endif

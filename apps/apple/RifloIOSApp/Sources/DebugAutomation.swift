#if DEBUG
import Foundation
import RifloKit

/// Yalnızca DEBUG: UI testlerinin tetiklediği akışlar. Ürün ekranlarında test kodu yok.
@MainActor
enum DebugAutomation {
    static func run(directory: DeviceDirectory, open: @escaping (RemoteSession) -> Void) {
        let arguments = CommandLine.arguments
        if arguments.contains("-uitest-demo") { directory.loadDemoDevices() }
        if arguments.contains("-uitest-autoconnect") {
            Task {
                for _ in 0..<80 {
                    if let device = Self.hasTestPeer ? Self.target(in: directory) : directory.nearbyDevices.first ?? directory.pairedDevices.first(where: \.isOnline),
                       let pin = try? String(contentsOfFile: "/tmp/riflo-test-pin", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) {
                        if !device.isPaired { try? await directory.pair(device, pin: pin) }
                        if let d = directory.device(id: device.id), let session = directory.connect(d) { open(session) }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(250))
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

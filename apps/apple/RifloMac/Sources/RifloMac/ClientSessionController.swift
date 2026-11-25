import CoreVideo
import Foundation
import Observation
import RifloCore
import RifloMedia

final class WeakControllerBox: @unchecked Sendable {
    @MainActor weak var controller: ClientSessionController?
}

final class RendererStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var renderer: MetalRenderer?

    func set(_ renderer: MetalRenderer?) {
        lock.lock()
        self.renderer = renderer
        lock.unlock()
    }

    func render(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        let renderer = self.renderer
        lock.unlock()
        renderer?.render(pixelBuffer: pixelBuffer)
    }
}

final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: RifloSession?

    var session: RifloSession? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ session: RifloSession?) {
        lock.lock()
        stored = session
        lock.unlock()
    }

    func close() {
        lock.lock()
        let session = stored
        stored = nil
        lock.unlock()
        session?.close()
    }
}

@Observable
@MainActor
final class ClientSessionController {
    let device: DiscoveredDevice
    private(set) var renderer: MetalRenderer?
    var connected = false
    var errorMessage: String?
    var rttText: String?
    var cursorX: Double = -1
    var cursorY: Double = -1
    var cursorVisible = false
    var codecText = "HEVC"
    var connectionKind = "LAN"

    private let client: RifloClientHandle
    private let decoder = DecodeEngine()
    private let sessionBox = SessionBox()
    private let rendererStorage = RendererStorage()
    fileprivate var clipboardSync: ClipboardSync?
    private let audioPlayback = AudioPlaybackEngine()
    private var connectThread: Thread?
    private var telemetryTask: Task<Void, Never>?
    private var stopped = false

    init(device: DiscoveredDevice, client: RifloClientHandle) {
        self.device = device
        self.client = client
    }

    nonisolated var session: RifloSession? {
        sessionBox.session
    }

    func start() {
        let renderer = try? MetalRenderer()
        self.renderer = renderer
        rendererStorage.set(renderer)
        decoder.output = self

        let box = sessionBox
        let decoderRef = decoder
        let device = self.device
        let client = self.client
        let weakBox = WeakControllerBox()
        weakBox.controller = self
        let thread = Thread {
            ClientSessionController.connectBlocking(
                client: client,
                device: device,
                decoder: decoderRef,
                box: box,
                weakBox: weakBox
            ) { session in
                Task { @MainActor in
                    guard let controller = weakBox.controller else { return }
                    controller.connected = true
                    controller.startTelemetry()
                    let sync = ClipboardSync { text in
                        Task.detached {
                            try? session.sendClipboardText(text)
                        }
                    }
                    controller.clipboardSync = sync
                    sync.start()
                    controller.audioPlayback.start()
                }
            } onError: { error in
                Task { @MainActor in
                    weakBox.controller?.errorMessage = "Bağlantı kurulamadı: \(error.localizedDescription)"
                }
            }
        }
        thread.name = "riflo-client-connect"
        thread.qualityOfService = .userInitiated
        connectThread = thread
        thread.start()
    }

    private nonisolated static func connectBlocking(
        client: RifloClientHandle,
        device: DiscoveredDevice,
        decoder: DecodeEngine,
        box: SessionBox,
        weakBox: WeakControllerBox,
        onConnected: @escaping @Sendable (RifloSession) -> Void,
        onError: @escaping @Sendable (any Error) -> Void
    ) {
        do {
            try client.trustPeer(device.peerId)
            let session = try client.connect(
                to: device,
                onFrame: { pts, keyframe, buffer in
                    guard let base = buffer.baseAddress, buffer.count > 0 else { return }
                    let data = Data(bytes: base, count: buffer.count)
                    if keyframe {
                        ClientSessionController.feedParameterSets(data: data, decoder: decoder)
                    }
                    if decoder.isReady {
                        decoder.decode(accessUnit: data, presentationTimeNs: pts)
                    }
                },
                onCursor: { event in
                    if case .cursorPosition(let x, let y) = event {
                        Task { @MainActor in
                            guard let controller = weakBox.controller else { return }
                            controller.cursorX = Double(x) / 65535.0
                            controller.cursorY = Double(y) / 65535.0
                            controller.cursorVisible = x >= 0 && y >= 0
                        }
                    }
                },
                onClipboard: { text in
                    Task { @MainActor in
                        weakBox.controller?.clipboardSync?.applyRemote(text)
                    }
                },
                onAudio: { pcm in
                    Task { @MainActor in
                        weakBox.controller?.audioPlayback.enqueuePcm(pcm)
                    }
                }
            )
            box.set(session)
            onConnected(session)
        } catch {
            onError(error)
        }
    }

    private nonisolated static func feedParameterSets(data: Data, decoder: DecodeEngine) {
        var vps: Data?
        var sps: Data?
        var pps: Data?
        let bytes = [UInt8](data)
        var nalStart = -1
        var index = 0

        func nalType(at start: Int) -> Int? {
            guard start + 4 < bytes.count else { return nil }
            return Int((bytes[start + 4] >> 1) & 0x3F)
        }

        while index + 5 < bytes.count {
            if bytes[index] == 0 && bytes[index + 1] == 0 && bytes[index + 2] == 0 && bytes[index + 3] == 1 {
                if nalStart >= 0, let type = nalType(at: nalStart) {
                    let nal = data.subdata(in: nalStart..<index)
                    switch type {
                    case 32: vps = nal
                    case 33: sps = nal
                    case 34: pps = nal
                    default: break
                    }
                }
                nalStart = index
                index += 4
            } else {
                index += 1
            }
        }
        guard let vps, let sps, let pps else { return }
        func strip(_ data: Data) -> Data {
            data.count > 4 ? data.subdata(in: 4..<data.count) : data
        }
        try? decoder.updateParameterSets(HEVCParameterSets(vps: strip(vps), sps: strip(sps), pps: strip(pps)))
    }

    private func startTelemetry() {
        let box = sessionBox
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let rtt = await Task.detached(priority: .utility) {
                    box.session?.measureRtt()
                }.value
                if let rtt, rtt != nil {
                    self.rttText = String(format: "%.1f ms", Double(rtt) / 1000.0)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    nonisolated func sendInput(_ event: InputEvent) {
        let eventCopy = event
        let box = sessionBox
        Task.detached(priority: .userInitiated) {
            try? box.session?.sendInput(eventCopy)
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        telemetryTask?.cancel()
        clipboardSync?.stop()
        clipboardSync = nil
        audioPlayback.stop()
        sessionBox.close()
        decoder.stop()
    }
}

extension ClientSessionController: DecodeOutput {
    nonisolated func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
        rendererStorage.render(pixelBuffer)
    }

    nonisolated func decodeEngineDidDropFrame(_ engine: DecodeEngine) {
        let box = sessionBox
        Task.detached {
            try? box.session?.requestKeyframe()
        }
    }
}

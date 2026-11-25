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

final class LastFramePtsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pts: UInt64 = 0

    func set(_ value: UInt64) {
        lock.lock()
        self.pts = value
        lock.unlock()
    }

    func get() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return pts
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
    var latencyText: String?
    var quality: UInt8 = 1
    var monitors: [RifloMonitorInfo] = []
    var activeMonitor: UInt8 = 0
    var cursorX: Double = -1
    var cursorY: Double = -1
    var cursorVisible = false
    var codecText = "HEVC"
    var connectionKind = "LAN"
    var incomingOffer: RifloSession.IncomingFileOffer?
    var transferProgressText: String?
    var transferActive = false

    private let client: RifloClientHandle
    private let decoder = DecodeEngine()
    private let sessionBox = SessionBox()
    private let rendererStorage = RendererStorage()
    fileprivate var clipboardSync: ClipboardSync?
    private let audioPlayback = AudioPlaybackEngine()
    private var connectThread: Thread?
    private var telemetryTask: Task<Void, Never>?
    private let lastFramePts = LastFramePtsBox()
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
                    Task.detached {
                        try? session.requestKeyframe()
                    }
                    controller.startTelemetry()
                    let sync = ClipboardSync { text in
                        Task.detached {
                            try? session.sendClipboardText(text)
                        }
                    }
                    controller.clipboardSync = sync
                    sync.start()
                    controller.audioPlayback.start()
                    session.setFileOfferHandler { offer in
                        Task { @MainActor in
                            weakBox.controller?.incomingOffer = offer
                        }
                    }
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
            session.setMonitorListHandler { monitors in
                Task { @MainActor in
                    weakBox.controller?.monitors = monitors
                }
            }
            onConnected(session)
        } catch {
            onError(error)
        }
    }

    private nonisolated static func feedParameterSets(data: Data, decoder: DecodeEngine) {
        // Wire formatı AVCC/hvcC: her NAL 4 bayt big-endian uzunluk öneki taşır.
        // Keyframe erişim biriminin başına host VPS/SPS/PPS gömer; annexb start code yoktur.
        var vps: Data?
        var sps: Data?
        var pps: Data?
        var offset = 0
        let bytes = [UInt8](data)
        while offset + 4 <= bytes.count {
            let length = Int(bytes[offset]) << 24
                | Int(bytes[offset + 1]) << 16
                | Int(bytes[offset + 2]) << 8
                | Int(bytes[offset + 3])
            guard length > 0, offset + 4 + length <= bytes.count else { break }
            let nalStart = offset + 4
            let nalType = Int((bytes[nalStart] >> 1) & 0x3F)
            let nal = data.subdata(in: nalStart..<(nalStart + length))
            switch nalType {
            case 32: vps = nal
            case 33: sps = nal
            case 34: pps = nal
            default: break
            }
            if vps != nil, sps != nil, pps != nil { break }
            offset = nalStart + length
        }
        guard let vps, let sps, let pps else { return }
        try? decoder.updateParameterSets(HEVCParameterSets(vps: vps, sps: sps, pps: pps))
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
                let ptsBox = self.lastFramePts
                let latency: Int64? = await Task.detached(priority: .utility) {
                    guard let session = box.session,
                          let offset = session.hostClockOffsetNs() else { return nil }
                    let pts = ptsBox.get()
                    guard pts > 0 else { return nil }
                    let hostNow = Int64(RifloSession.monotonicTimeNs()) + offset
                    return hostNow - Int64(pts)
                }.value
                if let latency {
                    self.latencyText = String(format: "%.1f ms", max(0.0, Double(latency) / 1_000_000.0))
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func selectMonitor(_ id: UInt8) {
        activeMonitor = id
        let box = sessionBox
        Task.detached(priority: .userInitiated) {
            try? box.session?.selectMonitor(id)
        }
    }

    func setQuality(_ quality: UInt8) {
        self.quality = quality
        let box = sessionBox
        Task.detached(priority: .userInitiated) {
            try? box.session?.setQuality(quality)
        }
    }

    nonisolated func sendInput(_ event: InputEvent) {
        let eventCopy = event
        let box = sessionBox
        Task.detached(priority: .userInitiated) {
            try? box.session?.sendInput(eventCopy)
        }
    }

    func sendFile(url: URL) {
        guard let session = sessionBox.session else { return }
        transferActive = true
        transferProgressText = "Hazırlanıyor…"
        let path = url.path
        Task.detached { [weak self] in
            try? session.sendFile(path: path) { done, total in
                Task { @MainActor in
                    guard let self else { return }
                    let mb = Double(done) / 1_048_576.0
                    let totalMb = Double(total) / 1_048_576.0
                    self.transferProgressText = String(format: "%.1f / %.1f MB", mb, totalMb)
                }
            } done: { status in
                Task { @MainActor in
                    guard let self else { return }
                    self.transferActive = false
                    self.transferProgressText = status == 0 ? "Gönderildi" : "Gönderim başarısız"
                }
            }
        }
    }

    func acceptIncomingOffer() {
        guard let offer = incomingOffer, let session = sessionBox.session else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard let downloads else { return }
        let safeName = offer.name.components(separatedBy: "/").last ?? "riflo-dosya"
        let dest = downloads.appendingPathComponent(safeName)
        try? session.acceptFile(transferId: offer.transferId, destPath: dest.path)
        incomingOffer = nil
        transferActive = true
        transferProgressText = "Alınıyor…"
    }

    func rejectIncomingOffer() {
        guard let offer = incomingOffer, let session = sessionBox.session else { return }
        try? session.rejectFile(transferId: offer.transferId)
        incomingOffer = nil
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
        lastFramePts.set(presentationTimeNs)
        rendererStorage.render(pixelBuffer)
    }

    nonisolated func decodeEngineDidDropFrame(_ engine: DecodeEngine) {
        let box = sessionBox
        Task.detached {
            try? box.session?.requestKeyframe()
        }
    }
}

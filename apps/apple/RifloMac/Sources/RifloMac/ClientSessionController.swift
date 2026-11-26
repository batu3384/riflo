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

final class FrameCounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func take() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let value = count
        count = 0
        return value
    }
}

final class PixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer

    init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

final class PreviewCaptureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func shouldCapture(every interval: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count == 15 || count % interval == 0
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
    var disconnected = false
    var errorMessage: String?
    var rttText: String?
    var rttMs: Double?
    var latencyText: String?
    var fpsText: String?
    var quality: UInt8 = 1
    var monitors: [RifloMonitorInfo] = []
    var activeMonitor: UInt8 = 0
    var cursorX: Double = -1
    var cursorY: Double = -1
    var cursorVisible = false
    var codecText = "HEVC"
    var audioMuted = false
    var clipboardEnabled = true
    var connectionKind: String { device.ip == "0.0.0.0" ? "WAN" : "LAN" }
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
    private let frameCounter = FrameCounterBox()
    private let previewCounter = PreviewCaptureCounter()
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
                    controller.startClipboardSyncIfNeeded(session: session)
                    controller.audioPlayback.start()
                    controller.audioPlayback.setMuted(controller.audioMuted)
                    session.setFileOfferHandler { offer in
                        Task { @MainActor in
                            weakBox.controller?.incomingOffer = offer
                        }
                    }
                    session.setRecvProgressHandler { _, done, total, status in
                        Task { @MainActor in
                            guard let controller = weakBox.controller else { return }
                            switch status {
                            case 0:
                                controller.transferActive = true
                                let mb = Double(done) / 1_048_576.0
                                let totalMb = Double(total) / 1_048_576.0
                                controller.transferProgressText = String(format: "%.1f / %.1f MB", mb, totalMb)
                            case 1:
                                controller.transferActive = false
                                controller.setTerminalTransferText("Alındı")
                            case -2:
                                controller.transferActive = false
                                controller.setTerminalTransferText("İptal edildi")
                            default:
                                controller.transferActive = false
                                controller.setTerminalTransferText("Alım başarısız")
                            }
                        }
                    }
                }
            } onError: { error in
                Task { @MainActor in
                    let message = (error as? RifloError)?.userFacingMessage ?? error.localizedDescription
                    weakBox.controller?.errorMessage = message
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
            let onFrame: (UInt64, UInt8, Bool, UnsafeRawBufferPointer) -> Void = { pts, codec, keyframe, buffer in
                guard let base = buffer.baseAddress, buffer.count > 0 else { return }
                let data = Data(bytes: base, count: buffer.count)
                if keyframe {
                    ClientSessionController.feedParameterSets(data: data, codec: codec, decoder: decoder)
                    if let videoCodec = VideoCodec(wireValue: codec) {
                        Task { @MainActor in
                            weakBox.controller?.codecText = videoCodec == .hevc ? "HEVC" : "H.264"
                        }
                    }
                }
                if decoder.isReady {
                    decoder.decode(accessUnit: data, presentationTimeNs: pts)
                }
            }
            let onCursor: (InputEvent) -> Void = { event in
                if case .cursorPosition(let x, let y) = event {
                    Task { @MainActor in
                        guard let controller = weakBox.controller else { return }
                        controller.cursorX = Double(x) / 65535.0
                        controller.cursorY = Double(y) / 65535.0
                        controller.cursorVisible = x >= 0 && y >= 0
                    }
                }
            }
            let onClipboard: (String) -> Void = { text in
                Task { @MainActor in
                    weakBox.controller?.clipboardSync?.applyRemote(text)
                }
            }
            let onAudio: ([Int16]) -> Void = { pcm in
                Task { @MainActor in
                    weakBox.controller?.audioPlayback.enqueuePcm(pcm)
                }
            }
            // WAN delegasyonu connect içinde — ip 0.0.0.0 ise connectRemote'a düşer
            let session = try client.connect(
                to: device,
                onFrame: onFrame, onCursor: onCursor, onClipboard: onClipboard, onAudio: onAudio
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

    private nonisolated static func feedParameterSets(data: Data, codec: UInt8, decoder: DecodeEngine) {
        guard let videoCodec = VideoCodec(wireValue: codec),
              let sets = HevcWireFormat.extractParameterSets(data: data, codec: videoCodec) else { return }
        try? decoder.updateParameterSets(sets)
    }

    private func startTelemetry() {
        let box = sessionBox
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // bağlantı kaybı algılama — kopma sonrası video donar; kullanıcı bilgilendirilmeli
                let closed = await Task.detached(priority: .utility) {
                    box.session?.isClosed ?? true
                }.value
                if closed, self.connected, !self.disconnected {
                    self.disconnected = true
                    self.connected = false
                    self.errorMessage = "Bağlantı koptu — yeniden bağlanabilirsiniz"
                }
                let rtt = await Task.detached(priority: .utility) {
                    box.session?.measureRtt()
                }.value
                if let rtt {
                    let rttMs = Double(rtt) / 1000.0
                    self.rttMs = rttMs
                    self.rttText = String(format: "%.1f ms", rttMs)
                }
                let fps = self.frameCounter.take() * 2
                self.fpsText = "\(fps) fps"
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

    func setAudioMuted(_ muted: Bool) {
        audioMuted = muted
        audioPlayback.setMuted(muted)
    }

    func setClipboardEnabled(_ enabled: Bool) {
        clipboardEnabled = enabled
        if enabled {
            if let session = sessionBox.session {
                startClipboardSyncIfNeeded(session: session)
            }
        } else {
            clipboardSync?.stop()
            clipboardSync = nil
        }
    }

    private func startClipboardSyncIfNeeded(session: RifloSession) {
        guard clipboardEnabled, clipboardSync == nil else { return }
        let sync = ClipboardSync { text in
            Task.detached {
                try? session.sendClipboardText(text)
            }
        }
        clipboardSync = sync
        sync.start()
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
                    self.setTerminalTransferText(status == 0 ? "Gönderildi" : "Gönderim başarısız")
                }
            }
        }
    }

    /// terminal transfer mesajları kalıcı badge'e dönüşmesin — birkaç saniye sonra temizlenir
    func setTerminalTransferText(_ text: String) {
        transferProgressText = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            await MainActor.run {
                guard let self, !self.transferActive, self.transferProgressText == text else { return }
                self.transferProgressText = nil
            }
        }
    }

    func acceptIncomingOffer() {
        guard let offer = incomingOffer, let session = sessionBox.session else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard let downloads else { return }
        let safeName = offer.name.components(separatedBy: "/").last ?? "riflo-dosya"
        let dest = downloads.appendingPathComponent(safeName)
        do {
            try session.acceptFile(transferId: offer.transferId, destPath: dest.path)
            incomingOffer = nil
            transferActive = true
            transferProgressText = "Alınıyor…"
        } catch {
            // teklif çoktan ölmüş olabilir — hata sessizce yutulursa kullanıcı
            // sonsuza kadar "Alınıyor…" görür
            incomingOffer = nil
            transferProgressText = "Alım başarısız"
        }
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
        frameCounter.increment()
        rendererStorage.render(pixelBuffer)
        if previewCounter.shouldCapture(every: 90) {
            let peerId = device.peerId
            let bufferBox = PixelBufferBox(pixelBuffer)
            DispatchQueue.global(qos: .utility).async {
                SessionPreviewStore.save(pixelBuffer: bufferBox.buffer, peerId: peerId)
            }
        }
    }

    nonisolated func decodeEngineDidDropFrame(_ engine: DecodeEngine) {
        let box = sessionBox
        Task.detached {
            try? box.session?.requestKeyframe()
        }
    }
}

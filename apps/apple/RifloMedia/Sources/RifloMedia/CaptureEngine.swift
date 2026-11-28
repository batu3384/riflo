#if os(macOS)
import CoreMedia
import CoreVideo
import ScreenCaptureKit

public protocol CaptureOutput: AnyObject, Sendable {
    func captureEngine(_ engine: CaptureEngine, didCapture frame: CapturedFrame)
    func captureEngine(_ engine: CaptureEngine, didFail error: MediaError)
}

public struct CaptureConfiguration: Sendable {
    public var width: Int
    public var height: Int
    public var minimumFrameInterval: CMTime
    public var queueDepth: Int
    public var captureAudio: Bool
    public var pixelFormat: OSType

    public init(width: Int, height: Int, fps: Int, queueDepth: Int = 4, captureAudio: Bool = false, pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
        self.width = width
        self.height = height
        self.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        self.queueDepth = queueDepth
        self.captureAudio = captureAudio
        self.pixelFormat = pixelFormat
    }
}

public final class CaptureEngine: NSObject, SCStreamOutput, @unchecked Sendable {
    public weak var output: (any CaptureOutput)?
    public weak var audioOutput: (any CaptureAudioOutput)?
    /// Ekran uyuyor ya da kare akışı boş: host ekranı uyandırır.
    public var onDisplayStalled: (@Sendable () -> Void)?

    private var stream: SCStream?
    private var lastDisplay: SCDisplay?
    private var lastConfiguration: CaptureConfiguration?
    private let outputQueue = DispatchQueue(label: "ai.riflo.capture", qos: .userInteractive)
    // ses dönüşümü + gönderimi video kare teslimini bekletmesin: ayrı kuyruk
    private let audioQueue = DispatchQueue(label: "ai.riflo.capture.audio", qos: .userInitiated)
    private var continuation: CheckedContinuation<Void, Error>?

    public override init() {
        super.init()
    }

    private var activeDisplay: SCDisplay?

    /// Tek inşa noktası: updateConfiguration full-replace çalıştığı için fps/çözünürlük
    /// güncellemeleri TÜM alanları yeniden yazmak zorunda — aksi halde ses kapanır,
    /// çözünürlük native'e sıçrar, renk uzayı sıfırlanır.
    private static func streamConfiguration(from configuration: CaptureConfiguration) -> SCStreamConfiguration {
        let streamConfig = SCStreamConfiguration()
        streamConfig.width = configuration.width
        streamConfig.height = configuration.height
        streamConfig.minimumFrameInterval = configuration.minimumFrameInterval
        streamConfig.queueDepth = configuration.queueDepth
        streamConfig.pixelFormat = configuration.pixelFormat
        streamConfig.showsCursor = false
        streamConfig.captureResolution = .best
        streamConfig.capturesAudio = configuration.captureAudio
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.colorSpaceName = CGColorSpace.displayP3
        return streamConfig
    }

    public func start(display: SCDisplay, configuration: CaptureConfiguration) async throws {
        activeDisplay = display
        lastDisplay = display
        lastConfiguration = configuration
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let streamConfig = Self.streamConfiguration(from: configuration)

        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
        if configuration.captureAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        self.stream = stream
        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            throw MediaError.captureUnavailable("startCapture failed: \(error.localizedDescription)")
        }
    }

    /// Verilen pencereleri yakalamanın dışında tutar — gizlilik kalkanı siyah penceresi
    /// host'ta görünür ama uzak istemciye gitmez. Boş listeyle filtre sıfırlanır.
    public func updateExclusions(_ windows: [SCWindow]) async {
        guard let stream, let display = activeDisplay else { return }
        let filter = SCContentFilter(display: display, excludingWindows: windows)
        try? await stream.updateContentFilter(filter)
    }

    public func updateFrameRate(fps: Int) async {
        guard let stream, fps > 0, var base = lastConfiguration else { return }
        let interval = CMTime(value: 1, timescale: CMTimeScale(fps))
        guard base.minimumFrameInterval != interval else { return }
        base.minimumFrameInterval = interval
        do {
            try await stream.updateConfiguration(Self.streamConfiguration(from: base))
            lastConfiguration = base
        } catch {}
    }

    /// Dinamik çözünürlük: SCK scaler capture'i hedef boyuta indirir — encode input
    /// boyutu degisir, EncodeEngine frame boyut mismatch'inde kendini restart eder.
    /// ABR dusuk bant genisliginde algirdiginda kaliteyi bitarta bogulmadan korumanin
    /// tek yolu cozunurlugu dusurmek (muadil parity).
    public func updateResolution(width: Int, height: Int) async {
        guard let stream, width > 0, height > 0, var base = lastConfiguration else { return }
        guard width != base.width || height != base.height else { return }
        base.width = width
        base.height = height
        do {
            try await stream.updateConfiguration(Self.streamConfiguration(from: base))
            lastConfiguration = base
        } catch {}
    }

    public func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    /// Akış susunca aynı ekranı yeniden açar. Kodlayıcıya dokunmaz.
    public func resume() async {
        guard let display = lastDisplay, let configuration = lastConfiguration else { return }
        await stop()
        try? await start(display: display, configuration: configuration)
    }

    public static func availableDisplays() async throws -> [SCDisplay] {
        let content = try await SCShareableContent.current
        return content.displays
    }

    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        if type == .audio {
            if CMSampleBufferDataIsReady(sampleBuffer) {
                audioOutput?.captureEngine(self, didCaptureAudio: sampleBuffer)
            }
            return
        }
        guard type == .screen, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let statusRaw = first[.status] as? Int
        else { return }
        if statusRaw == SCFrameStatus.idle.rawValue
            || statusRaw == SCFrameStatus.blank.rawValue
            || statusRaw == SCFrameStatus.suspended.rawValue {
            onDisplayStalled?()
            return
        }
        guard statusRaw == SCFrameStatus.complete.rawValue else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let nanos = pts.nanosecondsSafely
        output?.captureEngine(self, didCapture: CapturedFrame(
            pixelBuffer: pixelBuffer,
            presentationTimeNs: nanos
        ))
    }
}

#endif

import CoreMedia
import CoreVideo
import VideoToolbox

public protocol EncodeOutput: AnyObject, Sendable {
    func encodeEngine(_ engine: EncodeEngine, didProduce accessUnit: EncodedAccessUnit)
}

public struct EncodeConfiguration: Sendable {
    public var width: Int
    public var height: Int
    public var bitrate: Int
    public var expectedFrameRate: Int

    public init(width: Int, height: Int, bitrate: Int, expectedFrameRate: Int) {
        self.width = width
        self.height = height
        self.bitrate = bitrate
        self.expectedFrameRate = expectedFrameRate
    }
}

public final class EncodeEngine: @unchecked Sendable {
    public weak var output: (any EncodeOutput)?

    private var session: VTCompressionSession?
    private var forceNextKeyframe = false
    private let lock = NSLock()

    public init() {}

    public func start(configuration: EncodeConfiguration) throws {
        stop()
        var createdSession: VTCompressionSession?
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]
        let imageAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: configuration.width,
            kCVPixelBufferHeightKey: configuration.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(configuration.width),
            height: Int32(configuration.height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: imageAttributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: compressionOutputCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &createdSession
        )
        guard status == noErr, let session = createdSession else {
            throw MediaError.encoderCreationFailed(status)
        }
        self.session = session
        try configure(session: session, configuration: configuration)
    }

    private func configure(session: VTCompressionSession, configuration: EncodeConfiguration) throws {
        let required: [(CFString, Any)] = [
            (kVTCompressionPropertyKey_RealTime, true),
            (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_AverageBitRate, configuration.bitrate),
        ]
        for (key, value) in required {
            let status = VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
            if status != noErr {
                throw MediaError.encoderConfigurationFailed(status)
            }
        }
        let optional: [(CFString, Any)] = [
            (kVTCompressionPropertyKey_MaxFrameDelayCount, 1),
            (kVTCompressionPropertyKey_ExpectedFrameRate, configuration.expectedFrameRate),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel),
        ]
        for (key, value) in optional {
            VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
        }
    }

    public func setBitrate(_ bitrate: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFTypeRef)
    }

    public func requestKeyframe() {
        lock.lock()
        forceNextKeyframe = true
        lock.unlock()
    }

    public func encode(frame: CapturedFrame) {
        lock.lock()
        let forceKeyframe = forceNextKeyframe
        forceNextKeyframe = false
        lock.unlock()
        guard let session else { return }
        var properties: [CFString: Any] = [:]
        if forceKeyframe {
            properties[kVTEncodeFrameOptionKey_ForceKeyFrame] = true
        }
        let pts = CMTime(value: CMTimeValue(frame.presentationTimeNs), timescale: 1_000_000_000)
        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: frame.pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: properties.isEmpty ? nil : properties as CFDictionary,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    public func stop() {
        if let session {
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    fileprivate func handleOutput(status: OSStatus, sampleBuffer: CMSampleBuffer?) {
        guard status == noErr, let sampleBuffer, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
              let pointer else { return }
        let payload = Data(bytes: pointer, count: length)
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyframe = !notSync
        var parameterSets: HEVCParameterSets?
        if isKeyframe, let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) {
            parameterSets = Self.extractParameterSets(from: formatDescription)
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let nanos = pts.isValid && pts.timescale > 0
            ? UInt64(pts.value) * 1_000_000_000 / UInt64(pts.timescale)
            : 0
        output?.encodeEngine(self, didProduce: EncodedAccessUnit(
            data: payload,
            isKeyframe: isKeyframe,
            presentationTimeNs: nanos,
            parameterSets: parameterSets
        ))
    }

    private static func extractParameterSets(from description: CMFormatDescription) -> HEVCParameterSets? {
        var sets: [Data] = []
        var parameterSetCount = 0
        var headerLength: Int32 = 0
        for index in 0..<3 {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                description,
                parameterSetIndex: index,
                parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size,
                parameterSetCountOut: &parameterSetCount,
                nalUnitHeaderLengthOut: &headerLength
            )
            guard status == noErr, let pointer, size > 0 else { return nil }
            sets.append(Data(bytes: pointer, count: size))
        }
        guard sets.count == 3 else { return nil }
        return HEVCParameterSets(vps: sets[0], sps: sets[1], pps: sets[2])
    }
}

private let compressionOutputCallback: VTCompressionOutputCallback = { refcon, _, status, _, sampleBuffer in
    guard let refcon else { return }
    let engine = Unmanaged<EncodeEngine>.fromOpaque(refcon).takeUnretainedValue()
    engine.handleOutput(status: status, sampleBuffer: sampleBuffer)
}

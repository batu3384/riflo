#if os(macOS)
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
    public var codec: VideoCodec

    public init(width: Int, height: Int, bitrate: Int, expectedFrameRate: Int, codec: VideoCodec = .hevc) {
        self.width = width
        self.height = height
        self.bitrate = bitrate
        self.expectedFrameRate = expectedFrameRate
        self.codec = codec
    }
}

public final class EncodeEngine: @unchecked Sendable {
    public weak var output: (any EncodeOutput)?

    private var session: VTCompressionSession?
    private var codec: VideoCodec = .hevc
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
            codecType: configuration.codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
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
        self.codec = configuration.codec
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
        let profileLevel: CFString = configuration.codec == .hevc
            ? kVTProfileLevel_HEVC_Main_AutoLevel
            : kVTProfileLevel_H264_High_AutoLevel
        let optional: [(CFString, Any)] = [
            (kVTCompressionPropertyKey_MaxFrameDelayCount, 1),
            (kVTCompressionPropertyKey_ExpectedFrameRate, configuration.expectedFrameRate),
            (kVTCompressionPropertyKey_ProfileLevel, profileLevel),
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
        var parameterSets: CodecParameterSets?
        if isKeyframe, let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) {
            parameterSets = codec == .hevc
                ? Self.extractHevcParameterSets(from: formatDescription).map { .hevc($0) }
                : Self.extractH264ParameterSets(from: formatDescription).map { .h264(sps: $0, pps: $1) }
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let nanos = pts.nanosecondsSafely
        output?.encodeEngine(self, didProduce: EncodedAccessUnit(
            data: payload,
            isKeyframe: isKeyframe,
            presentationTimeNs: nanos,
            codec: codec,
            parameterSets: parameterSets
        ))
    }

    private static func extractHevcParameterSets(from description: CMFormatDescription) -> HEVCParameterSets? {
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

    private static func extractH264ParameterSets(from description: CMFormatDescription) -> (Data, Data)? {
        var collected: [Data] = []
        var parameterSetCount = 0
        var headerLength: Int32 = 0
        for index in 0..<2 {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                description,
                parameterSetIndex: index,
                parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size,
                parameterSetCountOut: &parameterSetCount,
                nalUnitHeaderLengthOut: &headerLength
            )
            guard status == noErr, let pointer, size > 0 else { return nil }
            collected.append(Data(bytes: pointer, count: size))
        }
        guard collected.count == 2 else { return nil }
        return (collected[0], collected[1])
    }
}

private let compressionOutputCallback: VTCompressionOutputCallback = { refcon, _, status, _, sampleBuffer in
    guard let refcon else { return }
    let engine = Unmanaged<EncodeEngine>.fromOpaque(refcon).takeUnretainedValue()
    engine.handleOutput(status: status, sampleBuffer: sampleBuffer)
}

#endif

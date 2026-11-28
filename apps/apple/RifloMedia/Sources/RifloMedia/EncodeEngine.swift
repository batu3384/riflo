#if os(macOS)
import CSharpEncoder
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
    /// Ardışık kareler bütçeyi aşınca bir kez çağrılır. Host donanıma döner.
    public var onSharpOverloaded: (@Sendable () -> Void)?

    private var session: VTCompressionSession?
    private var codec: VideoCodec = .hevc
    private var sessionWidth = 0
    private var sessionHeight = 0
    private var sessionConfig: EncodeConfiguration?
    private var forceNextKeyframe = false
    private let lock = NSLock()
    private var sharp: OpaquePointer?
    private var sharpWidth = 0
    private var sharpHeight = 0
    private var yPlane: [UInt8] = []
    private var uPlane: [UInt8] = []
    private var vPlane: [UInt8] = []
    private var sharpFrames = 0
    private var slowFrames = 0
    private var sharpGaveUp = false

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
        self.sessionWidth = configuration.width
        self.sessionHeight = configuration.height
        self.sessionConfig = configuration
        try configure(session: session, configuration: configuration)
    }

    deinit {
        stop()
    }

    /// Keskin profil: x264 high444, tam renk. Dengeli ve Akıcı bu yolu kullanmaz.
    public func startSharp(width: Int, height: Int, fps: Int, bitrate: Int) throws {
        stop()
        guard let opened = riflo_sharp_open(Int32(width), Int32(height), Int32(fps), Int32(bitrate)) else {
            throw MediaError.encoderCreationFailed(-1)
        }
        lock.lock()
        sharp = opened
        sharpWidth = width
        sharpHeight = height
        let count = width * height
        yPlane = [UInt8](repeating: 0, count: count)
        uPlane = [UInt8](repeating: 0, count: count)
        vPlane = [UInt8](repeating: 0, count: count)
        sharpFrames = 0
        slowFrames = 0
        sharpGaveUp = false
        codec = .h264
        lock.unlock()
    }

    public var isSharp: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sharp != nil && !sharpGaveUp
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
            // periyodik keyframe: gap/reconnect recovery'si buna dayanır — istemci
            // keyframe istemeden de zincir kendini iyileştirir (2sn, LAN'da maliyeti önemsiz)
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 2.0),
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
        let sharpEncoder = sharp
        let gaveUp = sharpGaveUp
        lock.unlock()
        if sharpEncoder != nil, !gaveUp {
            encodeSharp(frame: frame, forceKeyframe: forceKeyframe)
            return
        }
        // dinamik cozunurluk: capture scale degisince frame boyutu session'dan farkli
        // gelir — VT session boyutu sabittir, restart sart. restart sonrasi ilk frame
        // keyframe zorlanir: client delta zinciri kesintisiz devam eder
        let fw = CVPixelBufferGetWidth(frame.pixelBuffer)
        let fh = CVPixelBufferGetHeight(frame.pixelBuffer)
        if sessionWidth > 0, (fw != sessionWidth || fh != sessionHeight), var config = sessionConfig {
            config.width = fw
            config.height = fh
            try? start(configuration: config)
            forceNextKeyframe = true
        }
        guard let session else { return }
        var properties: [CFString: Any] = [:]
        if forceKeyframe || forceNextKeyframe {
            properties[kVTEncodeFrameOptionKey_ForceKeyFrame] = true
            forceNextKeyframe = false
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
        lock.lock()
        let sharpEncoder = sharp
        sharp = nil
        sharpGaveUp = false
        if let session {
            VTCompressionSessionInvalidate(session)
        }
        session = nil
        lock.unlock()
        if let sharpEncoder {
            riflo_sharp_close(sharpEncoder)
        }
    }

    private func encodeSharp(frame: CapturedFrame, forceKeyframe: Bool) {
        let started = ContinuousClock.now
        lock.lock()
        guard let encoder = sharp, !sharpGaveUp, writeI444(from: frame.pixelBuffer) else {
            lock.unlock()
            return
        }
        var bytes: UnsafePointer<UInt8>?
        var size: Int32 = 0
        var keyframe: Int32 = 0
        var status: Int32 = -1
        yPlane.withUnsafeBufferPointer { yBuf in
            uPlane.withUnsafeBufferPointer { uBuf in
                vPlane.withUnsafeBufferPointer { vBuf in
                    status = riflo_sharp_encode_i444(
                        encoder,
                        yBuf.baseAddress, Int32(sharpWidth),
                        uBuf.baseAddress, Int32(sharpWidth),
                        vBuf.baseAddress, Int32(sharpWidth),
                        forceKeyframe ? 1 : 0,
                        &bytes, &size, &keyframe
                    )
                }
            }
        }
        let payload: Data? = (status == 0 && bytes != nil && size > 0) ? Data(bytes: bytes!, count: Int(size)) : nil
        let isKeyframe = keyframe != 0
        let elapsed = started.duration(to: .now)
        sharpFrames += 1
        if sharpFrames > 8 && elapsed > .milliseconds(40) {
            slowFrames += 1
        } else if elapsed <= .milliseconds(40) {
            slowFrames = 0
        }
        let overloaded = slowFrames >= 30 && !sharpGaveUp
        if overloaded { sharpGaveUp = true }
        lock.unlock()
        if let payload {
            output?.encodeEngine(self, didProduce: EncodedAccessUnit(
                data: payload,
                isKeyframe: isKeyframe,
                presentationTimeNs: frame.presentationTimeNs,
                codec: .h264,
                parameterSets: nil
            ))
        }
        if overloaded {
            onSharpOverloaded?()
        }
    }

    /// BGRA kareyi BT.709 tam aralık I444 düzlemlerine yazar.
    private func writeI444(from pixelBuffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(pixelBuffer) == sharpWidth,
              CVPixelBufferGetHeight(pixelBuffer) == sharpHeight,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let src = base.assumingMemoryBound(to: UInt8.self)
        return yPlane.withUnsafeMutableBufferPointer { yBuf in
            uPlane.withUnsafeMutableBufferPointer { uBuf in
                vPlane.withUnsafeMutableBufferPointer { vBuf in
                    guard let y = yBuf.baseAddress, let u = uBuf.baseAddress, let v = vBuf.baseAddress else { return false }
                    for row in 0..<sharpHeight {
                        let rowBase = src.advanced(by: row * stride)
                        let dst = row * sharpWidth
                        for col in 0..<sharpWidth {
                            let pixel = rowBase.advanced(by: col * 4)
                            let b = Int(pixel[0])
                            let g = Int(pixel[1])
                            let r = Int(pixel[2])
                            let luma = (54 * r + 183 * g + 19 * b + 128) >> 8
                            let cb = ((-29 * r - 99 * g + 128 * b + 128) >> 8) + 128
                            let cr = ((128 * r - 116 * g - 12 * b + 128) >> 8) + 128
                            y[dst + col] = UInt8(clamping: luma)
                            u[dst + col] = UInt8(clamping: cb)
                            v[dst + col] = UInt8(clamping: cr)
                        }
                    }
                    return true
                }
            }
        }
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

import CoreMedia
import CoreVideo
import VideoToolbox

public protocol DecodeOutput: AnyObject, Sendable {
    func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64)
    func decodeEngineDidDropFrame(_ engine: DecodeEngine)
}

public final class DecodeEngine: @unchecked Sendable {
    public weak var output: (any DecodeOutput)?

    private var session: VTDecompressionSession?
    private var formatDescription: CMFormatDescription?
    /// Son uygulanan parametre setleri — her keyframe'de (2 sn'de bir) aynı setler
    /// yeniden gelir; değişmediyse session teardown + yeniden yaratım israfı yapılmaz.
    private var appliedParameterSets: CodecParameterSets?
    private let lock = NSLock()

    public init() {}

    deinit {
        // decompressionOutputRefCon unretained self: invalidate dönmeden callback
        // gelmez; session burada yıkılmazsa motor serbest kaldıktan sonra çağrı riski
        stop()
    }

    public func updateParameterSets(_ sets: CodecParameterSets) throws {
        lock.lock()
        let unchanged = appliedParameterSets == sets && session != nil
        lock.unlock()
        guard !unchanged else { return }
        let description = try Self.makeFormatDescription(sets: sets)
        let outputAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: Self.outputPixelFormat(sets),
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var createdSession: VTDecompressionSession?
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: decompressionCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: description,
            decoderSpecification: nil,
            imageBufferAttributes: outputAttributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &createdSession
        )
        guard createStatus == noErr, let createdSession else {
            throw MediaError.decoderCreationFailed(createStatus)
        }
        lock.lock()
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        self.session = createdSession
        self.formatDescription = description
        appliedParameterSets = sets
        lock.unlock()
    }

    public var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return session != nil
    }

    public func decode(accessUnit data: Data, presentationTimeNs: UInt64) {
        lock.lock()
        let session = self.session
        let description = self.formatDescription
        lock.unlock()
        guard let session, let description, !data.isEmpty else {
            output?.decodeEngineDidDropFrame(self)
            return
        }
        var blockBuffer: CMBlockBuffer?
        let copied = malloc(data.count)
        guard let copied else { return }
        data.copyBytes(to: copied.assumingMemoryBound(to: UInt8.self), count: data.count)
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: copied,
            blockLength: data.count,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == noErr, let blockBuffer else {
            free(copied)
            output?.decodeEngineDidDropFrame(self)
            return
        }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(presentationTimeNs), timescale: 1_000_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = data.count
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: description,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            output?.decodeEngineDidDropFrame(self)
            return
        }
        var flagsOut = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: &flagsOut
        )
        if decodeStatus != noErr {
            output?.decodeEngineDidDropFrame(self)
        }
    }

    public func stop() {
        lock.lock()
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDescription = nil
        appliedParameterSets = nil
        lock.unlock()
    }

    /// H264 high444 (profile_idc 244) tam renk düzlem ister. Diğer akışlar 4:2:0 kalır.
    private static func outputPixelFormat(_ sets: CodecParameterSets) -> OSType {
        guard case .h264(let sps, _) = sets, sps.count > 1, sps[sps.startIndex + 1] == 244 else {
            return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        return kCVPixelFormatType_444YpCbCr8BiPlanarFullRange
    }

    private static func makeFormatDescription(sets: CodecParameterSets) throws -> CMFormatDescription {
        var description: CMFormatDescription?
        let status: OSStatus
        switch sets {
        case .hevc(let hevc):
            status = withUnsafeParameterSetPointers(hevc.orderedNalsData) { pointers, sizes in
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 3,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    extensions: nil,
                    formatDescriptionOut: &description
                )
            }
        case .h264:
            status = withUnsafeParameterSetPointers(sets.orderedNals) { pointers, sizes in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &description
                )
            }
        }
        guard status == noErr, let description else {
            throw MediaError.decoderCreationFailed(status)
        }
        return description
    }

    fileprivate func handleDecoded(status: OSStatus, imageBuffer: CVImageBuffer?, presentationTimeStamp: CMTime) {
        guard status == noErr, let imageBuffer else {
            output?.decodeEngineDidDropFrame(self)
            return
        }
        let nanos = presentationTimeStamp.nanosecondsSafely
        output?.decodeEngine(self, didDecode: imageBuffer, presentationTimeNs: nanos)
    }
}

/// NAL listesi üzerinde nested withUnsafeBytes — 2 veya 3 elemanlı listeler için.
private func withUnsafeParameterSetPointers(
    _ nals: [Data],
    _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> OSStatus
) -> OSStatus {
    guard !nals.isEmpty else { return -1 }
    return nals[0].withUnsafeBytes { first in
        guard let firstBase = first.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        if nals.count == 1 {
            return invokePointerBody([firstBase], nals, body)
        }
        return nals[1].withUnsafeBytes { second in
            guard let secondBase = second.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            if nals.count == 2 {
                return invokePointerBody([firstBase, secondBase], nals, body)
            }
            return nals[2].withUnsafeBytes { third in
                guard let thirdBase = third.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                return invokePointerBody([firstBase, secondBase, thirdBase], nals, body)
            }
        }
    }
}

private func invokePointerBody(
    _ bases: [UnsafePointer<UInt8>],
    _ nals: [Data],
    _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> OSStatus
) -> OSStatus {
    let sizes = nals.map { $0.count }
    return bases.withUnsafeBufferPointer { pointerBuffer in
        sizes.withUnsafeBufferPointer { sizeBuffer in
            guard let pointerBase = pointerBuffer.baseAddress,
                  let sizeBase = sizeBuffer.baseAddress else { return -1 }
            return body(pointerBase, sizeBase)
        }
    }
}

private let decompressionCallback: VTDecompressionOutputCallback = { refcon, _, status, _, imageBuffer, presentationTimeStamp, _ in
    guard let refcon else { return }
    let engine = Unmanaged<DecodeEngine>.fromOpaque(refcon).takeUnretainedValue()
    engine.handleDecoded(status: status, imageBuffer: imageBuffer, presentationTimeStamp: presentationTimeStamp)
}

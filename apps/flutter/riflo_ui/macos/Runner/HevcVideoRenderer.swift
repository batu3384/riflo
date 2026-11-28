import Cocoa
import FlutterMacOS
import CoreMedia
import CoreVideo
import VideoToolbox

/// HEVC video renderer — rust tarafindan gelen annexb bitstream'i VideoToolbox ile
/// cozup Flutter texture olarak sunar. RifloMedia DecodeEngine'in minimal portu;
/// wire formati annexb, VT length-prefixed ister — donusum burada yapilir.
final class HevcVideoRenderer: NSObject, FlutterTexture {
    private var session: VTDecompressionSession?
    private var formatDescription: CMFormatDescription?
    private let lock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private let registry: FlutterTextureRegistry
    private(set) var textureId: Int64 = -1
    private var vps: Data?
    private var sps: Data?
    private var pps: Data?
    private var framesDecoded: Int = 0
    private var dbgKeyframes: Int = 0
    private var dbgSessionCreates: Int = 0
    private var dbgDecodesIssued: Int = 0
    private var dbgDrops: Int = 0

    init(registry: FlutterTextureRegistry) {
        self.registry = registry
        super.init()
        // engine run etmeden register invalid handle verir — lazy: ilk kullanimda
    }

    /// Engine calistiktan sonra ilk cagrida register eder; texture id'yi dondurur.
    func ensureRegistered() -> Int64 {
        if textureId < 0 {
            textureId = registry.register(self)
        }
        return textureId
    }

    // MARK: FlutterTexture

    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer = latestPixelBuffer else { return nil }
        return Unmanaged.passRetained(buffer)
    }

    // MARK: decode

    /// annexb access unit — keyframe'lerde VPS/SPS/PPS gomulu. ilk keyframe'de
    /// session kurulur, sonraki frame'ler length-prefixed'e cevrilip decode edilir.
    func decodeAnnexbFrame(_ data: Data, keyframe: Bool) {
        let nals = splitLengthPrefixed(data)
        guard !nals.isEmpty else { return }

        if keyframe {
            lock.lock(); dbgKeyframes += 1; lock.unlock()
            for nal in nals {
                guard nal.count > 2 else { continue }
                let nalType = (nal[nal.startIndex] >> 1) & 0x3F
                switch nalType {
                case 32: vps = nal
                case 33: sps = nal
                case 34: pps = nal
                default: break
                }
            }
            if let vps, let sps, let pps {
                try? recreateSession(vps: vps, sps: sps, pps: pps)
            }
        }

        lock.lock()
        let activeSession = session
        let description = formatDescription
        lock.unlock()
        guard let activeSession, let description else {
            lock.lock(); dbgDrops += 1; lock.unlock()
            return
        }

        // wire zaten length-prefixed — yalnizca vps/sps/pps nal'lerini cikar
        // (VT onlari format description'dan aliyor; bitstream'de tekrar hata verebilir)
        var lengthPrefixed = Data()
        for nal in nals {
            guard nal.count > 2 else { continue }
            let nalType = (nal[nal.startIndex] >> 1) & 0x3F
            if (32...34).contains(nalType) { continue }
            var len = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &len) { lengthPrefixed.append(contentsOf: $0) }
            lengthPrefixed.append(nal)
        }
        guard !lengthPrefixed.isEmpty else { return }

        var blockBuffer: CMBlockBuffer?
        let copied = malloc(lengthPrefixed.count)
        guard let copied else { return }
        lengthPrefixed.copyBytes(to: copied.assumingMemoryBound(to: UInt8.self), count: lengthPrefixed.count)
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: copied,
            blockLength: lengthPrefixed.count,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: lengthPrefixed.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == noErr, let blockBuffer else {
            free(copied)
            return
        }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(framesDecoded), timescale: 60),
            decodeTimeStamp: .invalid
        )
        var sampleSize = lengthPrefixed.count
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
        guard sampleStatus == noErr, let sampleBuffer else { return }
        var flagsOut = VTDecodeInfoFlags()
        lock.lock(); dbgDecodesIssued += 1; lock.unlock()
        VTDecompressionSessionDecodeFrame(
            activeSession,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: &flagsOut
        )
    }

    private func recreateSession(vps: Data, sps: Data, pps: Data) throws {
        var description: CMFormatDescription?
        let status = withUnsafeParameterSetPointers([vps, sps, pps]) { pointers, sizes in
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
        guard status == noErr, let description else { return }
        let outputAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var createdSession: VTDecompressionSession?
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: spikeDecompressionCallback,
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
            print("hevc-dbg: session create FAIL status=\(createStatus)")
            return
        }
        lock.lock(); dbgSessionCreates += 1; lock.unlock()
        lock.lock()
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        self.session = createdSession
        self.formatDescription = description
        lock.unlock()
    }

    fileprivate func handleDecoded(status: OSStatus, imageBuffer: CVImageBuffer?) {
        guard status == noErr, let imageBuffer else { return }
        lock.lock()
        latestPixelBuffer = imageBuffer
        framesDecoded += 1
        lock.unlock()
        registry.textureFrameAvailable(textureId)
    }

    var videoSize: [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer = latestPixelBuffer else { return [:] }
        return ["width": CVPixelBufferGetWidth(buffer), "height": CVPixelBufferGetHeight(buffer)]
    }

    var debugStats: [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        return [
            "decoded": framesDecoded,
            "keyframes": dbgKeyframes,
            "sessions": dbgSessionCreates,
            "issued": dbgDecodesIssued,
            "drops": dbgDrops
        ]
    }

    func disposeTexture() {
        lock.lock()
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDescription = nil
        latestPixelBuffer = nil
        lock.unlock()
        registry.unregisterTexture(textureId)
    }
}

/// wire formati zaten length-prefixed (hvcc tarzi) — annexb degil.
/// [4-byte big-endian len][nal][4-byte len][nal]... nal listesini cikarir.
private func splitLengthPrefixed(_ data: Data) -> [Data] {
    var nals: [Data] = []
    var i = data.startIndex
    let end = data.endIndex
    while i + 4 <= end {
        let len = (Int(data[i]) << 24) | (Int(data[i + 1]) << 16) | (Int(data[i + 2]) << 8) | Int(data[i + 3])
        let nalStart = i + 4
        guard len > 0, nalStart + len <= end else { break }
        nals.append(data[nalStart..<(nalStart + len)])
        i = nalStart + len
    }
    return nals
}

private func withUnsafeParameterSetPointers(
    _ nals: [Data],
    _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> OSStatus
) -> OSStatus {
    guard nals.count == 3 else { return -1 }
    return nals[0].withUnsafeBytes { first in
        guard let firstBase = first.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        return nals[1].withUnsafeBytes { second in
            guard let secondBase = second.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            return nals[2].withUnsafeBytes { third in
                guard let thirdBase = third.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                var bases = [firstBase, secondBase, thirdBase]
                var sizes = [nals[0].count, nals[1].count, nals[2].count]
                return bases.withUnsafeBufferPointer { pointerBuffer in
                    sizes.withUnsafeBufferPointer { sizeBuffer in
                        body(pointerBuffer.baseAddress!, sizeBuffer.baseAddress!)
                    }
                }
            }
        }
    }
}

private let spikeDecompressionCallback: VTDecompressionOutputCallback = { refcon, _, status, _, imageBuffer, _, _ in
    guard let refcon else { return }
    let renderer = Unmanaged<HevcVideoRenderer>.fromOpaque(refcon).takeUnretainedValue()
    renderer.handleDecoded(status: status, imageBuffer: imageBuffer)
}

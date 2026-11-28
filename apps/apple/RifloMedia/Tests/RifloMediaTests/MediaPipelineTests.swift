import CSharpEncoder
import CoreMedia
import CoreVideo
import VideoToolbox
import XCTest
@testable import RifloMedia

final class MediaPipelineTests: XCTestCase {
    final class EncodeSink: EncodeOutput, @unchecked Sendable {
        var units: [EncodedAccessUnit] = []
        var expectation: XCTestExpectation?
        func encodeEngine(_ engine: EncodeEngine, didProduce accessUnit: EncodedAccessUnit) {
            units.append(accessUnit)
            expectation?.fulfill()
        }
    }

    final class DecodeSink: DecodeOutput, @unchecked Sendable {
        var decoded: [(CVPixelBuffer, UInt64)] = []
        var expectation: XCTestExpectation?
        func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
            decoded.append((pixelBuffer, presentationTimeNs))
            expectation?.fulfill()
        }
        func decodeEngineDidDropFrame(_ engine: DecodeEngine) {}
    }

    private func makeNV12Frame(width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            attributes as CFDictionary, &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else { return nil }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        for row in 0..<height {
            let line = yBase.advanced(by: row * yStride).assumingMemoryBound(to: UInt8.self)
            for col in 0..<width {
                line[col] = UInt8((col * 255 / max(width - 1, 1)) & 0xff)
            }
        }
        for row in 0..<(height / 2) {
            let line = uvBase.advanced(by: row * uvStride).assumingMemoryBound(to: UInt8.self)
            for col in 0..<(width / 2) {
                line[col * 2] = 128
                line[col * 2 + 1] = 128
            }
        }
        return pixelBuffer
    }

    func testHardwareEncodeProducesHevcKeyframeWithParameterSets() throws {
        guard let frame = makeNV12Frame(width: 640, height: 480) else {
            return XCTFail("pixel buffer creation failed")
        }
        let engine = EncodeEngine()
        let sink = EncodeSink()
        engine.output = sink
        try engine.start(configuration: EncodeConfiguration(width: 640, height: 480, bitrate: 4_000_000, expectedFrameRate: 60))
        let expectation = XCTestExpectation(description: "encoded frame")
        sink.expectation = expectation
        engine.encode(frame: CapturedFrame(pixelBuffer: frame, presentationTimeNs: 1_000_000_000))
        wait(for: [expectation], timeout: 5.0)
        engine.stop()
        XCTAssertEqual(sink.units.count, 1)
        let unit = sink.units[0]
        XCTAssertTrue(unit.isKeyframe, "first encoded frame must be keyframe")
        XCTAssertNotNil(unit.parameterSets, "keyframe must carry VPS/SPS/PPS")
        XCTAssertGreaterThan(unit.data.count, 100, "HEVC payload must be non-trivial")
        guard case .hevc(let sets)? = unit.parameterSets else {
            return XCTFail("HEVC keyframe must carry HEVC parameter sets")
        }
        XCTAssertFalse(sets.vps.isEmpty)
        XCTAssertFalse(sets.sps.isEmpty)
        XCTAssertFalse(sets.pps.isEmpty)
    }

    /// Dinamik cozunurluk: capture scale degisince encode input boyutu session'dan
    /// farkli gelir — EncodeEngine kendini restart edip ilk frame'i keyframe uretmeli.
    func testEncodeAutoRestartsOnResolutionChange() throws {
        let engine = EncodeEngine()
        let sink = EncodeSink()
        engine.output = sink
        try engine.start(configuration: EncodeConfiguration(width: 640, height: 480, bitrate: 4_000_000, expectedFrameRate: 60))
        guard let first = makeNV12Frame(width: 640, height: 480) else {
            return XCTFail("pixel buffer creation failed")
        }
        let firstExp = XCTestExpectation(description: "first encoded")
        sink.expectation = firstExp
        engine.encode(frame: CapturedFrame(pixelBuffer: first, presentationTimeNs: 1_000_000_000))
        wait(for: [firstExp], timeout: 5.0)
        XCTAssertEqual(sink.units.count, 1)

        // boyut degisimi — capture scale down simulasyonu
        guard let scaled = makeNV12Frame(width: 320, height: 240) else {
            return XCTFail("scaled pixel buffer creation failed")
        }
        let secondExp = XCTestExpectation(description: "resized encoded")
        sink.expectation = secondExp
        engine.encode(frame: CapturedFrame(pixelBuffer: scaled, presentationTimeNs: 2_000_000_000))
        wait(for: [secondExp], timeout: 5.0)
        engine.stop()
        XCTAssertEqual(sink.units.count, 2)
        let resizedUnit = sink.units[1]
        XCTAssertTrue(resizedUnit.isKeyframe, "restart sonrasi ilk frame keyframe olmali — client delta zinciri kesintisiz devam eder")
        XCTAssertNotNil(resizedUnit.parameterSets, "restart keyframe'i yeni boyutun parameter setlerini tasimali")
    }

    func testEncodeDecodeRoundtripRestoresFrame() throws {
        guard let frame = makeNV12Frame(width: 640, height: 480) else {
            return XCTFail("pixel buffer creation failed")
        }
        let encoder = EncodeEngine()
        let encodeSink = EncodeSink()
        encoder.output = encodeSink
        try encoder.start(configuration: EncodeConfiguration(width: 640, height: 480, bitrate: 4_000_000, expectedFrameRate: 60))
        let encodeExpectation = XCTestExpectation(description: "encoded")
        encodeSink.expectation = encodeExpectation
        encoder.encode(frame: CapturedFrame(pixelBuffer: frame, presentationTimeNs: 1_000_000_000))
        wait(for: [encodeExpectation], timeout: 5.0)
        encoder.stop()
        guard let unit = encodeSink.units.first, let sets = unit.parameterSets else {
            return XCTFail("no encoded keyframe")
        }

        let decoder = DecodeEngine()
        let decodeSink = DecodeSink()
        decoder.output = decodeSink
        try decoder.updateParameterSets(sets)
        XCTAssertTrue(decoder.isReady)
        let decodeExpectation = XCTestExpectation(description: "decoded")
        decodeSink.expectation = decodeExpectation
        decoder.decode(accessUnit: unit.data, presentationTimeNs: unit.presentationTimeNs)
        wait(for: [decodeExpectation], timeout: 5.0)
        decoder.stop()
        XCTAssertEqual(decodeSink.decoded.count, 1)
        guard let (decodedBuffer, nanos) = decodeSink.decoded.first else { return }
        XCTAssertEqual(nanos, unit.presentationTimeNs, "timestamp must roundtrip")
        XCTAssertEqual(CVPixelBufferGetWidth(decodedBuffer), 640)
        XCTAssertEqual(CVPixelBufferGetHeight(decodedBuffer), 480)
    }

    /// 4:4:4 girdi VideoToolbox yazılım yolunda 4:4:4 kalmıyor.
    /// Çözücüden istenen doğal biçim 444f değilse Keskin profil bu kodlayıcıyla yapılamaz.
    func testVideoToolboxSubsamples444Input() throws {
        final class Box: @unchecked Sendable {
            var sample: CMSampleBuffer?
            let ready = DispatchSemaphore(value: 0)
        }
        let box = Box()
        var session: VTCompressionSession?
        let callback: VTCompressionOutputCallback = { refcon, _, status, _, sample in
            guard status == noErr, let sample, let refcon else { return }
            Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue().sample = sample
            Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue().ready.signal()
        }
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false
        ]
        let imageAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_444YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: 640,
            kCVPixelBufferHeightKey: 480,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: 640,
            height: 480,
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: imageAttributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: Unmanaged.passUnretained(box).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let session else {
            throw XCTSkip("VideoToolbox 4:4:4 oturumu açamadı: \(status)")
        }
        defer { VTCompressionSessionInvalidate(session) }
        guard let frame = make444Frame(width: 640, height: 480) else {
            return XCTFail("4:4:4 kare oluşturulamadı")
        }
        let encodeStatus = VTCompressionSessionEncodeFrame(
            session, imageBuffer: frame,
            presentationTimeStamp: CMTime(value: 1, timescale: 30),
            duration: .invalid, frameProperties: nil,
            sourceFrameRefcon: nil, infoFlagsOut: nil
        )
        XCTAssertEqual(encodeStatus, noErr)
        XCTAssertEqual(box.ready.wait(timeout: .now() + 5), .success)
        guard let sample = box.sample, let format = CMSampleBufferGetFormatDescription(sample) else {
            return XCTFail("kodlanmış kare yok")
        }
        final class Decoded: @unchecked Sendable {
            var format: OSType?
            var yHeight = 0
            var uvHeight = 0
            let ready = DispatchSemaphore(value: 0)
        }
        let decoded = Decoded()
        var decoder: VTDecompressionSession?
        let decodeCallback: VTDecompressionOutputCallback = { refcon, _, status, _, image, _, _ in
            guard status == noErr, let image, let refcon else { return }
            let box = Unmanaged<Decoded>.fromOpaque(refcon).takeUnretainedValue()
            box.format = CVPixelBufferGetPixelFormatType(image)
            box.yHeight = CVPixelBufferGetHeightOfPlane(image, 0)
            box.uvHeight = CVPixelBufferGetHeightOfPlane(image, 1)
            box.ready.signal()
        }
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: decodeCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(decoded).toOpaque()
        )
        let decodeCreate = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: nil,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &decoder
        )
        guard decodeCreate == noErr, let decoder else {
            return XCTFail("4:4:4 çözücü açılamadı: \(decodeCreate)")
        }
        defer { VTDecompressionSessionInvalidate(decoder) }
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            decoder, sampleBuffer: sample, flags: [], frameRefcon: nil, infoFlagsOut: nil
        )
        XCTAssertEqual(decodeStatus, noErr)
        XCTAssertEqual(decoded.ready.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(decoded.uvHeight * 2, decoded.yHeight, "VideoToolbox 4:4:4 girdiyi 4:2:0 yapıyor")
    }

    private func make444Frame(width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_444YpCbCr8BiPlanarFullRange,
            attributes as CFDictionary, &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        if let y = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            memset(y, 180, CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) * height)
        }
        if let uv = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            let row = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            let base = uv.assumingMemoryBound(to: UInt8.self)
            for i in 0..<(row * height / 2) {
                base[i] = i % 2 == 0 ? 90 : 160
            }
        }
        return pixelBuffer
    }

    func testABRBitrateUpdateAppliesToEncoder() throws {
        guard let frame = makeNV12Frame(width: 640, height: 480) else {
            return XCTFail("pixel buffer creation failed")
        }
        let encoder = EncodeEngine()
        try encoder.start(configuration: EncodeConfiguration(width: 640, height: 480, bitrate: 4_000_000, expectedFrameRate: 60))
        encoder.setBitrate(2_000_000)
        encoder.requestKeyframe()
        encoder.encode(frame: CapturedFrame(pixelBuffer: frame, presentationTimeNs: 0))
        encoder.stop()
    }

    func testX264Keeps444ChromaPlane() throws {
        let width = 320
        let height = 240
        guard let encoder = riflo_sharp_open(Int32(width), Int32(height), 30, 4_000_000) else {
            throw XCTSkip("x264 keskin kodlayıcı açılamadı")
        }
        defer { riflo_sharp_close(encoder) }
        let y = [UInt8](repeating: 140, count: width * height)
        let u = [UInt8](repeating: 90, count: width * height)
        let v = [UInt8](repeating: 200, count: width * height)
        var bytes: UnsafePointer<UInt8>?
        var size: Int32 = 0
        let status = y.withUnsafeBufferPointer { yBuf in
            u.withUnsafeBufferPointer { uBuf in
                v.withUnsafeBufferPointer { vBuf in
                    riflo_sharp_encode_i444(
                        encoder,
                        yBuf.baseAddress, Int32(width),
                        uBuf.baseAddress, Int32(width),
                        vBuf.baseAddress, Int32(width),
                        0, &bytes, &size, nil
                    )
                }
            }
        }
        XCTAssertEqual(status, 0)
        guard let bytes, size > 8 else { return XCTFail("x264 çıktı yok") }
        let buffer = Data(bytes: bytes, count: Int(size))
        var sets: [(Data, UInt8)] = []
        var offset = 0
        while offset + 4 <= buffer.count {
            let length = Int(buffer[offset]) << 24 | Int(buffer[offset + 1]) << 16 | Int(buffer[offset + 2]) << 8 | Int(buffer[offset + 3])
            let start = offset + 4
            guard length > 0, start + length <= buffer.count else { break }
            let nal = buffer.subdata(in: start..<(start + length))
            let kind = nal[0] & 0x1F
            if kind == 7 || kind == 8 { sets.append((nal, kind)) }
            offset = start + length
        }
        let sps = sets.filter { $0.1 == 7 }.map(\.0)
        let pps = sets.filter { $0.1 == 8 }.map(\.0)
        guard let sps0 = sps.first, let pps0 = pps.first else {
            return XCTFail("SPS/PPS yok")
        }
        var format: CMVideoFormatDescription?
        let pointers = [sps0, pps0].map { data -> UnsafePointer<UInt8> in
            let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: raw, count: data.count)
            return UnsafePointer(raw)
        }
        let sizes = [sps0.count, pps0.count]
        let create = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: 2,
            parameterSetPointers: pointers,
            parameterSetSizes: sizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &format
        )
        pointers.forEach { $0.deallocate() }
        guard create == noErr, let format else {
            return XCTFail("H264 biçimi açılamadı: \(create)")
        }
        final class Decoded: @unchecked Sendable {
            var yHeight = 0
            var uvHeight = 0
            let ready = DispatchSemaphore(value: 0)
        }
        let decoded = Decoded()
        var decoder: VTDecompressionSession?
        let callback: VTDecompressionOutputCallback = { refcon, _, status, _, image, _, _ in
            guard status == noErr, let image, let refcon else { return }
            let box = Unmanaged<Decoded>.fromOpaque(refcon).takeUnretainedValue()
            box.yHeight = CVPixelBufferGetHeightOfPlane(image, 0)
            box.uvHeight = CVPixelBufferGetHeightOfPlane(image, 1)
            box.ready.signal()
        }
        var record = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: callback,
            decompressionOutputRefCon: Unmanaged.passUnretained(decoded).toOpaque()
        )
        let decodeCreate = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_444YpCbCr8BiPlanarFullRange
            ] as CFDictionary,
            outputCallback: &record,
            decompressionSessionOut: &decoder
        )
        guard decodeCreate == noErr, let decoder else {
            return XCTFail("x264 çözücü açılamadı: \(decodeCreate)")
        }
        defer { VTDecompressionSessionInvalidate(decoder) }
        var block: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: buffer.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: buffer.count,
            flags: 0,
            blockBufferOut: &block
        )
        guard blockStatus == noErr, let block else { return XCTFail("blok yok") }
        buffer.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: buffer.count)
        }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: 1, timescale: 30), decodeTimeStamp: .invalid)
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: [buffer.count],
            sampleBufferOut: &sample
        )
        guard sampleStatus == noErr, let sample else { return XCTFail("örnek yok: \(sampleStatus)") }
        let decodeStatus = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], frameRefcon: nil, infoFlagsOut: nil)
        XCTAssertEqual(decodeStatus, noErr)
        XCTAssertEqual(decoded.ready.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(decoded.uvHeight, decoded.yHeight, "x264 4:4:4 renk düzlemi tam yükseklikte kalmalı")
    }

    func testSharpEngineEmitsHigh444FromBGRA() throws {
        let engine = EncodeEngine()
        let sink = EncodeSink()
        engine.output = sink
        try engine.startSharp(width: 64, height: 64, fps: 30, bitrate: 2_000_000)
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        guard let pixelBuffer else { return XCTFail("kare yok") }
        engine.encode(frame: CapturedFrame(pixelBuffer: pixelBuffer, presentationTimeNs: 1))
        let unit = try XCTUnwrap(sink.units.first)
        XCTAssertTrue(unit.isKeyframe)
        XCTAssertEqual(unit.codec, .h264)
        let sets = try XCTUnwrap(HevcWireFormat.extractParameterSets(data: unit.data, codec: .h264))
        guard case .h264(let sps, _) = sets else { return XCTFail("sps yok") }
        XCTAssertEqual(sps[sps.startIndex + 1], 244)
    }

    func testCompositorKeepsBothDisplaysInOneFrame() throws {
        let left = try Self.solidBGRA(width: 32, height: 32, b: 0, g: 0, r: 220)
        let right = try Self.solidBGRA(width: 32, height: 32, b: 220, g: 0, r: 0)
        let compositor = DisplayCompositor()
        let result = try XCTUnwrap(compositor.composite(left: left, right: right, width: 64, height: 32, pixelFormat: kCVPixelFormatType_32BGRA))
        XCTAssertEqual(result.placements.count, 2)
        XCTAssertLessThan(result.placements[0].midX, 0.5)
        XCTAssertGreaterThan(result.placements[1].midX, 0.5)
        let leftPixel = try Self.bgra(result.buffer, x: 8, y: 16)
        let rightPixel = try Self.bgra(result.buffer, x: 48, y: 16)
        XCTAssertGreaterThan(leftPixel.r, 150, "sol yarı kırmızı kalmalı")
        XCTAssertGreaterThan(rightPixel.b, 150, "sağ yarı mavi kalmalı")
    }

    private static func solidBGRA(width: Int, height: Int, b: UInt8, g: UInt8, r: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixel = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixel, [])
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { throw MediaError.captureUnavailable("adres yok") }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            for col in 0..<width {
                let index = row * stride + col * 4
                bytes[index] = b
                bytes[index + 1] = g
                bytes[index + 2] = r
                bytes[index + 3] = 255
            }
        }
        return pixel
    }

    private static func bgra(_ buffer: CVPixelBuffer, x: Int, y: Int) throws -> (b: UInt8, g: UInt8, r: UInt8) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw MediaError.captureUnavailable("adres yok") }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let index = y * stride + x * 4
        return (bytes[index], bytes[index + 1], bytes[index + 2])
    }

    func testSpanMapsEachHalfToItsDisplay() {
        let placements = [
            SpanPlacement(display: CGRect(x: 0, y: 0, width: 1000, height: 500), content: CGRect(x: 0, y: 0, width: 0.5, height: 1)),
            SpanPlacement(display: CGRect(x: 2000, y: 100, width: 800, height: 400), content: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        ]
        let left = SpanMap.screenPoint(x: 0, y: 0, placements: placements)
        let right = SpanMap.screenPoint(x: 65535, y: 65535, placements: placements)
        XCTAssertEqual(left?.x ?? -1, 0, accuracy: 1)
        XCTAssertEqual(left?.y ?? -1, 0, accuracy: 1)
        XCTAssertEqual(right?.x ?? -1, 2800, accuracy: 2)
        XCTAssertEqual(right?.y ?? -1, 500, accuracy: 2)
    }

    func testLatencySummaryIsRepeatable() {
        let summary = LatencySummary.make([30, 10, 20, 40])
        XCTAssertEqual(summary?.minimum, 10)
        XCTAssertEqual(summary?.median, 25)
        XCTAssertEqual(summary?.maximum, 40)
        XCTAssertEqual(summary?.count, 4)
    }

    func testLockedInputUsesHidTap() {
        XCTAssertEqual(InputInjector.deliveryTap(screenLocked: true), .cghidEventTap)
        XCTAssertEqual(InputInjector.deliveryTap(screenLocked: false), .cgSessionEventTap)
    }

    func testDisplayWakeSucceeds() {
        XCTAssertTrue(DisplayWake.wake())
        XCTAssertTrue(DisplayWake.holdDisplay())
        DisplayWake.releaseDisplay()
    }
}

import CoreVideo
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
}

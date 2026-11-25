import CoreMedia
import CoreVideo
import CoreGraphics

public enum MediaError: Error, Sendable {
    case captureUnavailable(String)
    case encoderCreationFailed(OSStatus)
    case encoderConfigurationFailed(OSStatus)
    case encodeFailed(OSStatus)
    case decoderCreationFailed(OSStatus)
    case decodeFailed(OSStatus)
    case missingParameterSets
    case malformedBitstream
    case metalUnavailable(String)
}

public struct EncodedAccessUnit: Sendable {
    public let data: Data
    public let isKeyframe: Bool
    public let presentationTimeNs: UInt64
    public let parameterSets: HEVCParameterSets?

    public init(data: Data, isKeyframe: Bool, presentationTimeNs: UInt64, parameterSets: HEVCParameterSets?) {
        self.data = data
        self.isKeyframe = isKeyframe
        self.presentationTimeNs = presentationTimeNs
        self.parameterSets = parameterSets
    }
}

public struct HEVCParameterSets: Sendable, Equatable {
    public let vps: Data
    public let sps: Data
    public let pps: Data

    public init(vps: Data, sps: Data, pps: Data) {
        self.vps = vps
        self.sps = sps
        self.pps = pps
    }
}

public struct CapturedFrame {
    public let pixelBuffer: CVPixelBuffer
    public let presentationTimeNs: UInt64

    public init(pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
        self.pixelBuffer = pixelBuffer
        self.presentationTimeNs = presentationTimeNs
    }
}


public extension CMTime {
    /// Taşmasız CMTime→nanosaniye dönüşümü: önce bölme, kalanla kesirli kısım.
    /// uptime-bazlı pts değerleri (~1e15 ns) doğrudan çarpımda UInt64'ü taşırır.
    var nanosecondsSafely: UInt64 {
        guard isValid, timescale > 0, value >= 0 else { return 0 }
        let scale = UInt64(timescale)
        let v = UInt64(value)
        let whole = v / scale
        let remainder = v % scale
        return whole &* 1_000_000_000 &+ remainder &* 1_000_000_000 / scale
    }
}

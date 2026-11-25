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
    public let codec: VideoCodec
    public let parameterSets: CodecParameterSets?

    /// riflo-protocol wire codec değeri (Hevc=1, H264=3)
    public var codecWireValue: UInt8 { codec.wireValue }

    public init(data: Data, isKeyframe: Bool, presentationTimeNs: UInt64, codec: VideoCodec = .hevc, parameterSets: CodecParameterSets?) {
        self.data = data
        self.isKeyframe = isKeyframe
        self.presentationTimeNs = presentationTimeNs
        self.codec = codec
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

    var orderedNalsData: [Data] { [vps, sps, pps] }
}

/// Wire üzerinde taşınan video codec'i — riflo-protocol Codec enum'unun medya karşılığı.
public enum VideoCodec: String, Sendable, CaseIterable {
    case hevc
    case h264

    /// riflo-protocol wire değeri: Hevc=1, Av1=2, H264=3
    public var wireValue: UInt8 {
        switch self {
        case .hevc: return 1
        case .h264: return 3
        }
    }

    public init?(wireValue: UInt8) {
        switch wireValue {
        case 1: self = .hevc
        case 3: self = .h264
        default: return nil
        }
    }
}

/// Codec-bağımsız parametre setleri — HEVC 3'lü (vps/sps/pps), H264 ikili (sps/pps).
public enum CodecParameterSets: Sendable, Equatable {
    case hevc(HEVCParameterSets)
    case h264(sps: Data, pps: Data)

    public var codec: VideoCodec {
        switch self {
        case .hevc: return .hevc
        case .h264: return .h264
        }
    }

    /// Wire gömme sırası — HEVC: vps,sps,pps; H264: sps,pps
    public var orderedNals: [Data] {
        switch self {
        case .hevc(let sets): return [sets.vps, sets.sps, sets.pps]
        case .h264(let sps, let pps): return [sps, pps]
        }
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

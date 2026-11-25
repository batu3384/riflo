import Foundation

/// Video wire formatı: AVCC — her NAL 4 bayt big-endian uzunluk öneki taşır.
/// Keyframe erişim birimlerinin başına parametre seti NAL'ları gömülür; client
/// decoder'ı wire üzerinden beslenir, ayrı kontrol kanalı gerekmez.
/// HEVC ve H264 için aynı taşıyıcı — NAL type ayrıştırması codec'e özgü.
public enum HevcWireFormat {

    /// Keyframe erişim biriminin başına length-prefixed parametre setlerini gömer.
    public static func embedParameterSets(accessUnit: EncodedAccessUnit) -> Data {
        guard accessUnit.isKeyframe, let sets = accessUnit.parameterSets else {
            return accessUnit.data
        }
        let nals = sets.orderedNals
        var prefixed = Data()
        prefixed.reserveCapacity(accessUnit.data.count + nals.reduce(0) { $0 + $1.count + 4 })
        for nal in nals {
            var length = UInt32(nal.count).bigEndian
            prefixed.append(Data(bytes: &length, count: 4))
            prefixed.append(nal)
        }
        prefixed.append(accessUnit.data)
        return prefixed
    }

    /// AVCC akışından ilk parametre seti grubunu çıkarır; bulunamazsa nil.
    /// HEVC: vps(32)/sps(33)/pps(34) — nal type (byte >> 1) & 0x3F.
    /// H264: sps(7)/pps(8) — nal type byte & 0x1F.
    public static func extractParameterSets(data: Data, codec: VideoCodec) -> CodecParameterSets? {
        var collected: [Int: Data] = [:]
        var offset = 0
        let bytes = [UInt8](data)
        let needed = codec == .hevc ? 3 : 2
        while offset + 4 <= bytes.count {
            let length = Int(bytes[offset]) << 24
                | Int(bytes[offset + 1]) << 16
                | Int(bytes[offset + 2]) << 8
                | Int(bytes[offset + 3])
            guard length > 0, offset + 4 + length <= bytes.count else { break }
            let nalStart = offset + 4
            let nalType: Int
            switch codec {
            case .hevc: nalType = Int((bytes[nalStart] >> 1) & 0x3F)
            case .h264: nalType = Int(bytes[nalStart] & 0x1F)
            }
            let nal = data.subdata(in: nalStart..<(nalStart + length))
            let interesting: Bool
            switch codec {
            case .hevc: interesting = (32...34).contains(nalType)
            case .h264: interesting = nalType == 7 || nalType == 8
            }
            if interesting { collected[nalType] = nal }
            if collected.count >= needed { break }
            offset = nalStart + length
        }
        switch codec {
        case .hevc:
            guard let vps = collected[32], let sps = collected[33], let pps = collected[34] else { return nil }
            return .hevc(HEVCParameterSets(vps: vps, sps: sps, pps: pps))
        case .h264:
            guard let sps = collected[7], let pps = collected[8] else { return nil }
            return .h264(sps: sps, pps: pps)
        }
    }
}

import Foundation

/// HEVC wire formatı: AVCC — her NAL 4 bayt big-endian uzunluk öneki taşır.
/// Keyframe erişim birimlerinin başına VPS/SPS/PPS NAL'ları gömülür; client
/// decoder'ı wire üzerinden beslenir, ayrı kontrol kanalı gerekmez.
public enum HevcWireFormat {

    /// Keyframe erişim biriminin başına length-prefixed parametre setlerini gömer.
    public static func embedParameterSets(accessUnit: EncodedAccessUnit) -> Data {
        guard accessUnit.isKeyframe, let sets = accessUnit.parameterSets else {
            return accessUnit.data
        }
        var prefixed = Data()
        prefixed.reserveCapacity(accessUnit.data.count + sets.vps.count + sets.sps.count + sets.pps.count + 12)
        for nal in [sets.vps, sets.sps, sets.pps] {
            var length = UInt32(nal.count).bigEndian
            prefixed.append(Data(bytes: &length, count: 4))
            prefixed.append(nal)
        }
        prefixed.append(accessUnit.data)
        return prefixed
    }

    /// AVCC akışından ilk parametre seti üçlüsünü çıkarır; bulunamazsa nil.
    public static func extractParameterSets(data: Data) -> HEVCParameterSets? {
        var vps: Data?
        var sps: Data?
        var pps: Data?
        var offset = 0
        let bytes = [UInt8](data)
        while offset + 4 <= bytes.count {
            let length = Int(bytes[offset]) << 24
                | Int(bytes[offset + 1]) << 16
                | Int(bytes[offset + 2]) << 8
                | Int(bytes[offset + 3])
            guard length > 0, offset + 4 + length <= bytes.count else { break }
            let nalStart = offset + 4
            let nalType = Int((bytes[nalStart] >> 1) & 0x3F)
            let nal = data.subdata(in: nalStart..<(nalStart + length))
            switch nalType {
            case 32: vps = nal
            case 33: sps = nal
            case 34: pps = nal
            default: break
            }
            if vps != nil, sps != nil, pps != nil { break }
            offset = nalStart + length
        }
        guard let vps, let sps, let pps else { return nil }
        return HEVCParameterSets(vps: vps, sps: sps, pps: pps)
    }
}

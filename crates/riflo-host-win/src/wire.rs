//! HEVC wire formatı dönüşüm yardımcıları — platformdan bağımsız, test edilebilir.

/// Length-prefixed NAL dizisini Annex B start-code'lu hale çevirir.
/// Wire formatı: her NAL öncesinde 4 bayt big-endian uzunluk.
pub fn length_prefixed_to_annexb(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len() + 16);
    let mut cursor = 0_usize;
    while cursor + 4 <= data.len() {
        let len = u32::from_be_bytes([
            data[cursor],
            data[cursor + 1],
            data[cursor + 2],
            data[cursor + 3],
        ]) as usize;
        cursor += 4;
        if len == 0 || cursor + len > data.len() {
            break;
        }
        out.extend_from_slice(&[0, 0, 0, 1]);
        out.extend_from_slice(&data[cursor..cursor + len]);
        cursor += len;
    }
    out
}

/// Emulation prevention strip: ebsp -> rbsp (00 00 03 -> 00 00).
fn strip_emulation_prevention(nal: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(nal.len());
    let mut i = 0;
    while i < nal.len() {
        if i >= 2 && nal[i] == 3 && nal[i - 1] == 0 && nal[i - 2] == 0 {
            i += 1;
            continue;
        }
        out.push(nal[i]);
        i += 1;
    }
    out
}

/// Length-prefixed keyframe bitstream'inden VPS/SPS/PPS extract edip
/// HEVCDecoderConfigurationRecord (hvcC) uretir — WebCodecs `description` olarak
/// kullanilir. Windows MF hardware HEVC decode ancak bu description ile calisiyor;
/// annexb stream'de decoder kareleri sessizce yutuyordu (PC'de kanitlandi).
pub fn build_hvcc_from_length_prefixed(data: &[u8]) -> Option<Vec<u8>> {
    // nal'lari length-prefixed formattan cikar
    let mut vps: Vec<&[u8]> = Vec::new();
    let mut sps: Vec<&[u8]> = Vec::new();
    let mut pps: Vec<&[u8]> = Vec::new();
    let mut cursor = 0_usize;
    while cursor + 4 <= data.len() {
        let len = u32::from_be_bytes([
            data[cursor], data[cursor + 1], data[cursor + 2], data[cursor + 3],
        ]) as usize;
        cursor += 4;
        if len == 0 || cursor + len > data.len() {
            break;
        }
        let nal = &data[cursor..cursor + len];
        let nal_type = (nal[0] >> 1) & 0x3f;
        match nal_type {
            32 => vps.push(nal),
            33 => sps.push(nal),
            34 => pps.push(nal),
            _ => {}
        }
        cursor += len;
    }
    if vps.is_empty() || sps.is_empty() || pps.is_empty() {
        return None;
    }
    // sps profile_tier_level: nal header 2 byte + sps header 1 byte sonrasi
    let sps_rbsp = strip_emulation_prevention(sps[0]);
    if sps_rbsp.len() < 15 {
        return None;
    }
    let ptl = 3_usize;
    let profile_byte = sps_rbsp[ptl];
    let compat = &sps_rbsp[ptl + 1..ptl + 5];
    let constraint = &sps_rbsp[ptl + 5..ptl + 11];
    let level = sps_rbsp[ptl + 11];

    let arrays: [(u8, &[&[u8]]); 3] = [(32, &vps), (33, &sps), (34, &pps)];
    let mut size = 23_usize;
    for (_, nals) in &arrays {
        size += 3;
        for n in *nals {
            size += 2 + n.len();
        }
    }
    let mut out = Vec::with_capacity(size);
    out.push(1u8); // configurationVersion
    out.push(profile_byte);
    out.extend_from_slice(compat);
    out.extend_from_slice(constraint);
    out.push(level);
    out.extend_from_slice(&0xf000u16.to_be_bytes()); // min_spatial_segmentation unknown
    out.push(0xfc); // parallelismType unknown
    out.push(0xfc | 1); // chromaFormat 4:2:0
    out.push(0xf8); // bitDepthLumaMinus8 = 0
    out.push(0xf8); // bitDepthChromaMinus8 = 0
    out.extend_from_slice(&0u16.to_be_bytes()); // avgFrameRate unknown
    out.push(0x0f); // numTemporalLayers=1, lengthSizeMinusOne=3
    out.push(arrays.len() as u8);
    for (nal_type, nals) in &arrays {
        out.push(0x80 | nal_type); // array_completeness=1 + type
        out.extend_from_slice(&(nals.len() as u16).to_be_bytes());
        for n in *nals {
            out.extend_from_slice(&(n.len() as u16).to_be_bytes());
            out.extend_from_slice(n);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::length_prefixed_to_annexb;

    #[test]
    fn length_prefixed_conversion_produces_start_codes() {
        let wire = [0, 0, 0, 3, 0xaa, 0xbb, 0xcc, 0, 0, 0, 2, 0xdd, 0xee];
        let annexb = length_prefixed_to_annexb(&wire);
        let expected = [0, 0, 0, 1, 0xaa, 0xbb, 0xcc, 0, 0, 0, 1, 0xdd, 0xee];
        assert_eq!(annexb, expected, "annexb layout");
    }

    #[test]
    fn length_prefixed_truncated_nal_stops_cleanly() {
        let wire = [0, 0, 0, 5, 0xaa];
        assert!(
            length_prefixed_to_annexb(&wire).is_empty(),
            "truncated input must not panic"
        );
    }

    #[test]
    fn length_prefixed_empty_input_is_empty() {
        assert!(length_prefixed_to_annexb(&[]).is_empty());
    }

    #[test]
    fn hvcc_builds_valid_record() {
        use super::build_hvcc_from_length_prefixed;
        // vps(type 32), sps(type 33, 15+ byte), pps(type 34) length-prefixed
        let vps = [0x40u8, 0x01, 0x0c, 0x01];
        let mut sps = vec![0x42u8, 0x01, 0x01]; // nal header + sps header
        sps.extend_from_slice(&[0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0x90, 0x00, 0x00, 0x03, 0x00, 0x00, 0x5d, 0x99]); // ptl + padding (emulation prevention icerir)
        let pps = [0x44u8, 0x01, 0xc0];
        let mut wire = Vec::new();
        for nal in [&vps[..], &sps[..], &pps[..]] {
            wire.extend_from_slice(&(nal.len() as u32).to_be_bytes());
            wire.extend_from_slice(nal);
        }
        let hvcc = build_hvcc_from_length_prefixed(&wire).expect("hvcc kurulmali");
        assert_eq!(hvcc[0], 1, "configurationVersion");
        assert_eq!(hvcc[1], 0x01, "profile byte (rbsp strip sonrasi offset)");
        assert_eq!(hvcc[22], 3, "numOfArrays");
        // vps array header: completeness bit + type 32
        assert_eq!(hvcc[23], 0x80 | 32, "vps array header");
    }

    #[test]
    fn hvcc_returns_none_without_parameter_sets() {
        use super::build_hvcc_from_length_prefixed;
        // sadece slice nal (type 1) — parameter set yok
        let slice = [0x02u8, 0x01, 0xaa];
        let mut wire = Vec::new();
        wire.extend_from_slice(&(slice.len() as u32).to_be_bytes());
        wire.extend_from_slice(&slice);
        assert!(build_hvcc_from_length_prefixed(&wire).is_none());
    }
}

/// Annex B start-code'lu NAL dizisini length-prefixed wire formatina cevirir.
/// MF sequence header blob'u annexb gelir; wire formati length-prefixed oldugu
/// icin keyframe prepend'inde donusum gerekir.
pub fn annexb_to_length_prefixed(data: &[u8]) -> Vec<u8> {
    // start-code sinirlarini bul (00 00 01 veya 00 00 00 01)
    let mut starts: Vec<(usize, usize)> = Vec::new(); // (nal_baslangic, sc_len)
    let mut i = 0_usize;
    while i + 3 <= data.len() {
        if data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1 {
            starts.push((i + 3, 3));
            i += 3;
        } else if i + 4 <= data.len()
            && data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 0 && data[i + 3] == 1
        {
            starts.push((i + 4, 4));
            i += 4;
        } else {
            i += 1;
        }
    }
    let mut out = Vec::with_capacity(data.len());
    for (idx, (start, _)) in starts.iter().enumerate() {
        let end = if idx + 1 < starts.len() {
            // sonraki start-code'un baslangici: sc_len kadar geri
            let (ns, nsl) = starts[idx + 1];
            ns - nsl
        } else {
            data.len()
        };
        if end <= *start {
            continue;
        }
        let nal = &data[*start..end];
        // trailing zero'lar start-code'un parcasi olabilir — trim
        let nal_len = {
            let mut l = nal.len();
            while l > 1 && nal[l - 1] == 0 {
                l -= 1;
            }
            l
        };
        if nal_len == 0 {
            continue;
        }
        out.extend_from_slice(&(nal_len as u32).to_be_bytes());
        out.extend_from_slice(&nal[..nal_len]);
    }
    out
}

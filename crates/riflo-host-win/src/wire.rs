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
}

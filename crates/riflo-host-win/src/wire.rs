//! HEVC wire formatı dönüşüm yardımcıları — platformdan bağımsız, test edilebilir.

use std::fmt;

/// Wire format ayrıştırma hatası — encoder çıkışı asla sessizce ham Annex B
/// olarak gönderilmez; bozuk format çağırana typed hata olarak döner.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WireFormatError {
    EmptyInput,
    TruncatedLengthPrefix { offset: usize },
    InvalidNalLength { offset: usize, length: usize },
    MissingAnnexBStartCode,
    InvalidAnnexBPrefix,
    InvalidAnnexBNal { index: usize, length: usize },
}

impl fmt::Display for WireFormatError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::EmptyInput => write!(f, "empty access unit"),
            Self::TruncatedLengthPrefix { offset } => {
                write!(f, "truncated length prefix at byte {offset}")
            }
            Self::InvalidNalLength { offset, length } => {
                write!(f, "invalid nal length {length} at byte {offset}")
            }
            Self::MissingAnnexBStartCode => write!(f, "annexb start code missing"),
            Self::InvalidAnnexBPrefix => write!(f, "non-zero bytes before first annexb start code"),
            Self::InvalidAnnexBNal { index, length } => {
                write!(f, "invalid annexb nal {index} length {length}")
            }
        }
    }
}

impl std::error::Error for WireFormatError {}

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

/// Length-prefixed HEVC access unit içindeki her NAL için callback çalıştırır.
/// HEVC NAL header'ı iki bayt olduğundan sıfır/bir baytlık boyutlar malformed sayılır.
fn for_each_length_prefixed_nal<'a>(
    data: &'a [u8],
    mut visit: impl FnMut(&'a [u8]),
) -> std::result::Result<(), WireFormatError> {
    if data.is_empty() {
        return Err(WireFormatError::EmptyInput);
    }
    let mut offset = 0_usize;
    while offset < data.len() {
        let remaining = data.len() - offset;
        if remaining < 4 {
            return Err(WireFormatError::TruncatedLengthPrefix { offset });
        }
        let len = u32::from_be_bytes([
            data[offset],
            data[offset + 1],
            data[offset + 2],
            data[offset + 3],
        ]) as usize;
        if len < 2 {
            return Err(WireFormatError::InvalidNalLength {
                offset,
                length: len,
            });
        }
        if len > remaining - 4 {
            return Err(WireFormatError::TruncatedLengthPrefix { offset });
        }
        let start = offset + 4;
        let end = start + len;
        visit(&data[start..end]);
        offset = end;
    }
    Ok(())
}

/// Access unit'in baştan sona canonical length-prefixed HEVC olduğunu doğrular.
pub fn validate_hevc_length_prefixed(data: &[u8]) -> std::result::Result<(), WireFormatError> {
    for_each_length_prefixed_nal(data, |_| {})
}

/// Annex B start-code'lu NAL dizisini length-prefixed wire formatina cevirir.
/// MF sequence header blob'u ve MFT encoder çıkışı annexb gelir; wire formati
/// length-prefixed olduğu için gönderim öncesi dönüşüm zorunludur.
///
/// Eski lenient sürüm malformed input'ta boş Vec döndürüyor ve caller ham
/// annexb'ye fallback yapabiliyordu. Bu sürüm hatayı açıkça döndürür; başarılı
/// dönüş canonical length-prefixed olarak tekrar doğrulanır.
pub fn annexb_to_length_prefixed(data: &[u8]) -> std::result::Result<Vec<u8>, WireFormatError> {
    if data.is_empty() {
        return Err(WireFormatError::EmptyInput);
    }
    if data.len() < 3 {
        return Err(WireFormatError::MissingAnnexBStartCode);
    }
    // EPB sayesinde 00 00 01 dizisi NAL payload'ında bulunmaz; dört sıfırlı
    // start-code'larda ilk sıfır leading zero byte olarak prefix'te kalır.
    let mut starts = Vec::new();
    for index in 0..=data.len() - 3 {
        if data[index] == 0 && data[index + 1] == 0 && data[index + 2] == 1 {
            starts.push(index);
        }
    }
    if starts.is_empty() {
        return Err(WireFormatError::MissingAnnexBStartCode);
    }
    if data[..starts[0]].iter().any(|byte| *byte != 0) {
        return Err(WireFormatError::InvalidAnnexBPrefix);
    }

    let mut out = Vec::with_capacity(data.len());
    for (index, start_code) in starts.iter().enumerate() {
        let nal_start = start_code + 3;
        let scan_end = if index + 1 < starts.len() {
            starts[index + 1]
        } else {
            data.len()
        };
        if scan_end < nal_start {
            return Err(WireFormatError::InvalidAnnexBNal { index, length: 0 });
        }
        // trailing_zero_8bits / sonraki start-code'un leading zero byte'ları NAL'a ait değil
        let mut nal_end = scan_end;
        while nal_end > nal_start && data[nal_end - 1] == 0 {
            nal_end -= 1;
        }
        let nal_len = nal_end - nal_start;
        if nal_len < 2 {
            return Err(WireFormatError::InvalidAnnexBNal {
                index,
                length: nal_len,
            });
        }
        out.extend_from_slice(&(nal_len as u32).to_be_bytes());
        out.extend_from_slice(&data[nal_start..nal_end]);
    }
    validate_hevc_length_prefixed(&out)?;
    Ok(out)
}

/// Encoder access unit'ini wire formatına normalize eder.
///
/// MFT çıkışı bilinen yapılandırmada Annex B'dir. Bazı encoder yolları zaten
/// length-prefixed üretirse olduğu gibi geçer; her iki durumda da dönen buffer
/// canonical length-prefixed doğrulamasından geçmiştir. Ham Annex B'nin wire'a
/// düşmesi yapı olarak imkânsızdır — hata döner, fallback yoktur.
pub fn hevc_encoder_output_to_wire(data: &[u8]) -> std::result::Result<Vec<u8>, WireFormatError> {
    if validate_hevc_length_prefixed(data).is_ok() {
        return Ok(data.to_vec());
    }
    annexb_to_length_prefixed(data)
}

/// length-prefixed akışta vps(32)+sps(33)+pps(34) üçü de var mı.
pub(crate) fn has_hevc_param_sets(data: &[u8]) -> bool {
    let mut mask = 0_u8;
    if for_each_length_prefixed_nal(data, |nal| match (nal[0] >> 1) & 0x3f {
        32 => mask |= 1,
        33 => mask |= 2,
        34 => mask |= 4,
        _ => {}
    })
    .is_err()
    {
        return false;
    }
    mask == 7
}

/// Length-prefixed keyframe'den vps/sps/pps NAL'larını yine length-prefixed
/// düzende çıkarır. Üçü de yoksa None — eksik set decoder'a güvenle verilemez.
pub(crate) fn extract_hevc_parameter_sets(data: &[u8]) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let mut found = 0_u8;
    if for_each_length_prefixed_nal(data, |nal| {
        let nal_type = (nal[0] >> 1) & 0x3f;
        if (32..=34).contains(&nal_type) {
            out.extend_from_slice(&(nal.len() as u32).to_be_bytes());
            out.extend_from_slice(nal);
            found |= 1 << (nal_type - 32);
        }
    })
    .is_err()
    {
        return None;
    }
    (found == 7).then_some(out)
}

/// HEVC length-prefixed akışta IDR keyframe var mı.
/// Wire keyframe bayrağı bitstream gerçeğinden gelmelidir: force_keyframe ile
/// üretilen IDR'ler kontrol bayrağına değil stream'e yazılır.
pub(crate) fn is_hevc_keyframe(data: &[u8]) -> bool {
    let mut keyframe = false;
    let mut first_vcl_seen = false;
    if for_each_length_prefixed_nal(data, |nal| {
        if first_vcl_seen {
            return;
        }
        let nal_type = (nal[0] >> 1) & 0x3f;
        // 0-31 VCL; 19=IDR_W_RADL, 20=IDR_N_LP
        if nal_type < 32 {
            first_vcl_seen = true;
            keyframe = nal_type == 19 || nal_type == 20;
        }
    })
    .is_err()
    {
        return false;
    }
    keyframe
}

/// Encoder örneği/yapılandırma generation'ına bağlı parameter-set cache'i.
///
/// SPS çözünürlük ve profil taşır; global veya generation'sız cache eski encoder'ın
/// setlerini yeni stream'e prepend eder. Capture loop her encoder rebuild'inde
/// generation'ı artırıp `invalidate_for_generation` çağırır — eski set yapısal
/// olarak yeni generation'a taşınamaz.
#[derive(Debug, Clone)]
pub(crate) struct HevcParameterSetCache {
    generation: u64,
    sets: Option<Vec<u8>>,
}

impl HevcParameterSetCache {
    pub(crate) const fn new(generation: u64) -> Self {
        Self {
            generation,
            sets: None,
        }
    }

    pub(crate) fn invalidate_for_generation(&mut self, generation: u64) {
        if self.generation != generation {
            self.generation = generation;
            self.sets = None;
        }
    }

    pub(crate) fn cached(&self) -> Option<&[u8]> {
        self.sets.as_deref()
    }

    /// Complete vps/sps/pps bulursa cache'ler; generation içinde ilk complete
    /// set tek gerçek kabul edilir (aynı encoder config içinde değişmez).
    pub(crate) fn observe_access_unit(&mut self, data: &[u8]) -> bool {
        if self.sets.is_none()
            && let Some(sets) = extract_hevc_parameter_sets(data)
        {
            self.sets = Some(sets);
        }
        self.sets.is_some()
    }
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
            data[cursor],
            data[cursor + 1],
            data[cursor + 2],
            data[cursor + 3],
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
    use super::{
        HevcParameterSetCache, annexb_to_length_prefixed, extract_hevc_parameter_sets,
        has_hevc_param_sets, hevc_encoder_output_to_wire, is_hevc_keyframe,
        length_prefixed_to_annexb, validate_hevc_length_prefixed,
    };

    fn push_nal(out: &mut Vec<u8>, nal: &[u8]) {
        out.extend_from_slice(&(nal.len() as u32).to_be_bytes());
        out.extend_from_slice(nal);
    }

    fn parameter_set_access_unit() -> Vec<u8> {
        // nal header ilk baytı: type = (byte >> 1) & 0x3f
        let vps = [32 << 1, 1, 0xaa];
        let sps = [33 << 1, 1, 0xbb];
        let pps = [34 << 1, 1, 0xcc];
        let idr = [20 << 1, 1, 0xdd];
        let mut out = Vec::new();
        for nal in [&vps[..], &sps[..], &pps[..], &idr[..]] {
            push_nal(&mut out, nal);
        }
        out
    }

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
    fn annexb_conversion_is_strict_and_produces_valid_wire() {
        let annexb = [
            0,
            0,
            0,
            1,
            32 << 1,
            1,
            0xaa, // vps
            0,
            0,
            0,
            1,
            33 << 1,
            1,
            0xbb, // sps
            0,
            0,
            0,
            1,
            34 << 1,
            1,
            0xcc, // pps
            0,
            0,
            0,
            1,
            20 << 1,
            1,
            0xdd, // idr
        ];
        let converted = annexb_to_length_prefixed(&annexb).expect("annexb convert edilmeli");
        assert!(
            validate_hevc_length_prefixed(&converted).is_ok(),
            "canonical length-prefixed output"
        );
        assert_ne!(&converted[..4], &[0, 0, 0, 1], "output never annexb");
        assert!(has_hevc_param_sets(&converted));
        assert!(is_hevc_keyframe(&converted));
    }

    #[test]
    fn annexb_strict_conversion_roundtrips_length_prefixed_wire() {
        let wire = parameter_set_access_unit();
        let annexb = length_prefixed_to_annexb(&wire);
        let converted = annexb_to_length_prefixed(&annexb).expect("roundtrip");
        assert_eq!(converted, wire);
    }

    #[test]
    fn annexb_conversion_rejects_garbage_instead_of_empty_success() {
        assert!(annexb_to_length_prefixed(b"not an annexb stream").is_err());
        assert!(annexb_to_length_prefixed(&[]).is_err());
    }

    #[test]
    fn encoder_output_never_falls_back_to_raw_annexb() {
        let annexb = [0, 0, 0, 1, 20 << 1, 1, 0xdd];
        let normalized = hevc_encoder_output_to_wire(&annexb).expect("normalize edilmeli");
        assert_ne!(normalized, annexb, "raw annexb wire'a çıkamaz");
        assert!(validate_hevc_length_prefixed(&normalized).is_ok());
        assert!(hevc_encoder_output_to_wire(b"garbage").is_err());
    }

    #[test]
    fn already_length_prefixed_encoder_output_passes_unchanged() {
        let wire = parameter_set_access_unit();
        let normalized = hevc_encoder_output_to_wire(&wire).expect("valid wire");
        assert_eq!(normalized, wire);
    }

    #[test]
    fn parameter_set_cache_invalidates_across_encoder_generations() {
        let wire = parameter_set_access_unit();
        let mut cache = HevcParameterSetCache::new(1);
        assert!(cache.observe_access_unit(&wire));
        assert!(cache.cached().is_some());

        cache.invalidate_for_generation(2);
        assert!(
            cache.cached().is_none(),
            "yeni encoder generation'ı eski SPS'i taşıyamaz"
        );

        cache.invalidate_for_generation(2);
        assert!(cache.cached().is_none(), "same-generation no-op");
    }

    #[test]
    fn parameter_set_cache_requires_all_three_sets() {
        let idr = [20 << 1, 1, 0xdd];
        let mut wire = Vec::new();
        push_nal(&mut wire, &idr);
        assert!(extract_hevc_parameter_sets(&wire).is_none());
        let mut cache = HevcParameterSetCache::new(1);
        assert!(!cache.observe_access_unit(&wire));
        assert!(cache.cached().is_none());
    }

    #[test]
    fn keyframe_detection_ignores_non_idr_vcl() {
        let non_idr = [1 << 1, 1, 0xdd];
        let mut wire = Vec::new();
        push_nal(&mut wire, &non_idr);
        assert!(!is_hevc_keyframe(&wire));
    }

    #[test]
    fn hvcc_builds_valid_record() {
        use super::build_hvcc_from_length_prefixed;
        // vps(type 32), sps(type 33, 15+ byte), pps(type 34) length-prefixed
        let vps = [0x40u8, 0x01, 0x0c, 0x01];
        let mut sps = vec![0x42u8, 0x01, 0x01]; // nal header + sps header
        sps.extend_from_slice(&[
            0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0x90, 0x00, 0x00, 0x03, 0x00, 0x00, 0x5d, 0x99,
        ]); // ptl + padding (emulation prevention icerir)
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

//! PCM frame alignment yardımcıları — platformdan bağımsız ve test edilebilir.
//!
//! Wire/Opus sözleşmesi 48kHz stereo 20ms'lik tam frame'lerdir
//! (`riflo_audio::FRAME_PCM_LEN` interleaved örnek). WASAPI paketleri sistem
//! periyoduna göre 10ms veya başka parçalar döndürebilir; network katmanına
//! yalnızca tam wire frame'i çıkarmak zorunludur.

/// WASAPI parçalarını tam 20ms wire frame'lerine hizalar.
/// Kuyrukta en fazla bir frame'den az örnek kalır; bellek bounded'dır.
#[derive(Debug, Default)]
pub(crate) struct PcmFrameAligner {
    pending: Vec<i16>,
}

impl PcmFrameAligner {
    pub(crate) const fn new() -> Self {
        Self {
            pending: Vec::new(),
        }
    }

    /// Yeni örnekleri ekler ve tamamlanan tüm wire frame'lerini döndürür.
    /// Son eksik parça bir sonraki çağrıya taşınır — asla kısmî frame emit edilmez.
    pub(crate) fn push_and_drain_wire_frames(&mut self, input: &[i16]) -> Vec<i16> {
        self.pending.extend_from_slice(input);
        let frame_len = riflo_audio::FRAME_PCM_LEN;
        let complete_len = (self.pending.len() / frame_len) * frame_len;
        if complete_len == 0 {
            return Vec::new();
        }
        self.pending.drain(..complete_len).collect()
    }

    #[cfg(test)]
    fn pending_len(&self) -> usize {
        self.pending.len()
    }
}

/// Stereo interleaved PCM'den çıkış cihazının kanal düzenine örnek seçer.
///
/// Mono çıkışta stereo ortalaması alınır; stereo ve üstünde L/R ilk iki kanala
/// yazılır, geri kalan kanallar sessizdir. Eksik input örneği sıfır sayılır.
pub(crate) fn stereo_channel_sample(
    pcm: &[i16],
    frame_index: usize,
    output_channel: usize,
    output_channels: usize,
) -> i16 {
    if output_channels == 0 || output_channel >= output_channels {
        return 0;
    }
    let Some(base) = frame_index.checked_mul(2) else {
        return 0;
    };
    let left = pcm.get(base).copied().unwrap_or(0);
    let right = pcm.get(base.saturating_add(1)).copied().unwrap_or(0);
    if output_channels == 1 {
        return ((i32::from(left) + i32::from(right)) / 2) as i16;
    }
    match output_channel {
        0 => left,
        1 => right,
        _ => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::{PcmFrameAligner, stereo_channel_sample};

    #[test]
    fn aligner_joins_two_10ms_packets_into_one_wire_frame() {
        let half = riflo_audio::FRAME_PCM_LEN / 2;
        let mut aligner = PcmFrameAligner::new();
        assert!(
            aligner
                .push_and_drain_wire_frames(&vec![1; half])
                .is_empty()
        );
        assert_eq!(aligner.pending_len(), half);

        let out = aligner.push_and_drain_wire_frames(&vec![2; half]);
        assert_eq!(out.len(), riflo_audio::FRAME_PCM_LEN);
        assert_eq!(&out[..half], vec![1; half].as_slice());
        assert_eq!(&out[half..], vec![2; half].as_slice());
        assert_eq!(aligner.pending_len(), 0);
    }

    #[test]
    fn aligner_never_emits_partial_frame() {
        let mut aligner = PcmFrameAligner::new();
        let partial = vec![7; riflo_audio::FRAME_PCM_LEN - 1];
        assert!(aligner.push_and_drain_wire_frames(&partial).is_empty());
        assert_eq!(aligner.pending_len(), riflo_audio::FRAME_PCM_LEN - 1);

        let out = aligner.push_and_drain_wire_frames(&[8]);
        assert_eq!(out.len(), riflo_audio::FRAME_PCM_LEN);
        assert_eq!(*out.last().expect("frame"), 8);
    }

    #[test]
    fn aligner_drains_multiple_complete_frames_and_keeps_remainder() {
        let frame = riflo_audio::FRAME_PCM_LEN;
        let mut input = vec![3; frame * 2 + 5];
        input[frame * 2] = 9;
        let mut aligner = PcmFrameAligner::new();
        let out = aligner.push_and_drain_wire_frames(&input);
        assert_eq!(out.len(), frame * 2);
        assert_eq!(aligner.pending_len(), 5);
    }

    #[test]
    fn stereo_to_stereo_channel_mapping_is_frame_aligned() {
        let pcm = [100, 200, 300, 400];
        assert_eq!(stereo_channel_sample(&pcm, 0, 0, 2), 100);
        assert_eq!(stereo_channel_sample(&pcm, 0, 1, 2), 200);
        assert_eq!(stereo_channel_sample(&pcm, 1, 0, 2), 300);
        assert_eq!(stereo_channel_sample(&pcm, 1, 1, 2), 400);
    }

    #[test]
    fn surround_output_keeps_center_and_lfe_silent() {
        let pcm = [1000, 2000];
        assert_eq!(stereo_channel_sample(&pcm, 0, 0, 6), 1000);
        assert_eq!(stereo_channel_sample(&pcm, 0, 1, 6), 2000);
        for channel in 2..6 {
            assert_eq!(stereo_channel_sample(&pcm, 0, channel, 6), 0);
        }
    }

    #[test]
    fn mono_output_mixes_stereo_without_overflow() {
        assert_eq!(
            stereo_channel_sample(&[i16::MAX, i16::MAX], 0, 0, 1),
            i16::MAX
        );
        assert_eq!(stereo_channel_sample(&[1000, -1000], 0, 0, 1), 0);
        assert_eq!(stereo_channel_sample(&[100], 0, 0, 0), 0);
    }
}

use std::time::Instant;

use riflo_audio::{
    AudioDecoder, AudioEncoder, FRAME_PCM_LEN, FRAME_SAMPLES, JitterBuffer, JitterBufferConfig,
    MAX_PACKET_BYTES, PopResult,
};

fn sine_frame(freq: f32, offset: usize) -> Vec<i16> {
    (0..FRAME_SAMPLES)
        .flat_map(|i| {
            let t = (offset + i) as f32 / 48_000.0;
            let sample = (t * freq * 2.0 * std::f32::consts::PI).sin() * 12_000.0;
            [sample as i16, sample as i16]
        })
        .collect()
}

#[test]
fn opus_encode_decode_roundtrip_produces_audible_pcm() {
    let mut encoder = AudioEncoder::new().expect("encoder");
    let mut decoder = AudioDecoder::new().expect("decoder");
    let pcm = sine_frame(440.0, 0);
    let mut packet = [0_u8; MAX_PACKET_BYTES];
    let len = encoder.encode_frame(&pcm, &mut packet).expect("encode");
    assert!(len > 10, "opus packet must be non-trivial, got {len}");
    assert!(len < MAX_PACKET_BYTES);
    let mut decoded = vec![0_i16; FRAME_PCM_LEN];
    let samples = decoder
        .decode_frame(&packet[..len], &mut decoded)
        .expect("decode");
    assert_eq!(samples, FRAME_SAMPLES);
    let energy: u64 = decoded.iter().map(|s| u64::from(s.unsigned_abs())).sum();
    assert!(energy > 100_000, "decoded frame must carry signal energy");
}

#[test]
fn encode_frame_is_realtime_capable() {
    let mut encoder = AudioEncoder::new().expect("encoder");
    let pcm = sine_frame(440.0, 0);
    let mut packet = [0_u8; MAX_PACKET_BYTES];
    encoder.encode_frame(&pcm, &mut packet).expect("warmup");
    let started = Instant::now();
    let iterations = 20;
    let mut total_len = 0;
    for _ in 0..iterations {
        total_len += encoder.encode_frame(&pcm, &mut packet).expect("encode");
    }
    let elapsed = started.elapsed();
    let per_frame = elapsed / iterations;
    assert!(
        per_frame.as_millis() < 20,
        "encode must be faster than 20ms realtime budget, got {per_frame:?}"
    );
    assert!(total_len > 0);
}

#[test]
fn jitter_buffer_plays_in_order_and_conceals_gaps() {
    let mut buffer = JitterBuffer::new(JitterBufferConfig {
        initial_depth: 4,
        ..JitterBufferConfig::default()
    });
    for seq in [1_u32, 2, 4] {
        buffer.insert(seq, &[seq as u8], 1_000);
    }
    assert_eq!(buffer.pop().0, PopResult::Empty, "waits for target depth");
    buffer.insert(3, &[3], 1_000);
    let (result, packet) = buffer.pop();
    assert_eq!(result, PopResult::Packet);
    assert_eq!(packet.expect("packet"), vec![1]);
    assert_eq!(buffer.pop().1.expect("packet"), vec![2]);
    assert_eq!(buffer.pop().1.expect("packet"), vec![3]);
    assert_eq!(buffer.pop().1.expect("packet"), vec![4]);
}

#[test]
fn jitter_buffer_concealment_on_missing_packet() {
    let mut buffer = JitterBuffer::new(JitterBufferConfig {
        initial_depth: 2,
        ..JitterBufferConfig::default()
    });
    buffer.insert(1, &[1], 1_000);
    buffer.insert(2, &[2], 1_000);
    buffer.insert(4, &[4], 1_000);
    assert_eq!(buffer.pop().1.expect("p"), vec![1]);
    assert_eq!(buffer.pop().1.expect("p"), vec![2]);
    let (result, _) = buffer.pop();
    assert_eq!(result, PopResult::Concealed, "missing seq 3 concealed");
    assert_eq!(buffer.pop().1.expect("p"), vec![4]);
    let stats = buffer.stats();
    assert_eq!(stats.concealed, 1);
}

#[test]
fn jitter_buffer_drops_late_packets() {
    let mut buffer = JitterBuffer::new(JitterBufferConfig {
        initial_depth: 2,
        ..JitterBufferConfig::default()
    });
    buffer.insert(5, &[5], 1_000);
    buffer.insert(6, &[6], 1_000);
    assert_eq!(buffer.pop().1.expect("p"), vec![5]);
    buffer.insert(5, &[5], 1_000);
    assert_eq!(buffer.stats().late, 1, "already-played seq counted late");
}

#[test]
fn jitter_buffer_depth_adapts_to_jitter() {
    let mut buffer = JitterBuffer::new(JitterBufferConfig::default());
    let initial = buffer.target_depth();
    for seq in 1..30_u32 {
        let transit = if seq % 2 == 0 { 1_000 } else { 90_000 };
        buffer.insert(seq, &[0], transit);
        while buffer.pop().0 != PopResult::Empty {}
    }
    assert!(
        buffer.target_depth() > initial,
        "high jitter must grow target depth: {initial} -> {}",
        buffer.target_depth()
    );
}

use bytes::BytesMut;
use riflo_audio::{
    AudioDecoder, AudioEncoder, FRAME_PCM_LEN, FRAME_SAMPLES, JitterBuffer, JitterBufferConfig,
    PopResult,
};
use riflo_protocol::{AudioFrameRef, encode_audio_frame, parse_audio_frame};

use crate::{NetError, Result, RifloConnection};

pub struct AudioSender {
    encoder: AudioEncoder,
    seq: u32,
    timestamp48k: u32,
    scratch: BytesMut,
    opus_scratch: Vec<u8>,
}

impl AudioSender {
    pub fn new() -> Result<Self> {
        Ok(Self {
            encoder: AudioEncoder::new().map_err(|err| NetError::Audio(err.to_string()))?,
            seq: 0,
            timestamp48k: 0,
            scratch: BytesMut::with_capacity(1600),
            opus_scratch: vec![0_u8; riflo_audio::MAX_PACKET_BYTES],
        })
    }

    pub fn send_pcm(&mut self, connection: &RifloConnection, pcm: &[i16]) -> Result<usize> {
        if !pcm.len().is_multiple_of(FRAME_PCM_LEN) {
            return Err(NetError::InvalidConfig(
                "audio pcm length must be a multiple of one 20ms stereo frame".to_string(),
            ));
        }
        let mut sent = 0_usize;
        for frame in pcm.chunks_exact(FRAME_PCM_LEN) {
            let encoded_len = self
                .encoder
                .encode_frame(frame, &mut self.opus_scratch)
                .map_err(|err| NetError::Audio(err.to_string()))?;
            self.scratch.clear();
            encode_audio_frame(
                AudioFrameRef {
                    seq: self.seq,
                    timestamp48k: self.timestamp48k,
                    dtx: false,
                    payload: &self.opus_scratch[..encoded_len],
                },
                &mut self.scratch,
            )?;
            connection.send_datagram(self.scratch.clone().freeze())?;
            self.seq = self.seq.wrapping_add(1);
            self.timestamp48k = self.timestamp48k.wrapping_add(FRAME_SAMPLES as u32);
            sent += 1;
        }
        Ok(sent)
    }
}

pub type AudioPcmCallback = Box<dyn FnMut(&[i16]) + Send>;

pub struct AudioPlayer {
    jitter: JitterBuffer,
    decoder: AudioDecoder,
    pcm_scratch: Vec<i16>,
    silence: Vec<i16>,
}

impl AudioPlayer {
    pub fn new(target_depth_frames: u32) -> Result<Self> {
        let config = JitterBufferConfig {
            initial_depth: target_depth_frames,
            ..JitterBufferConfig::default()
        };
        Ok(Self {
            jitter: JitterBuffer::new(config),
            decoder: AudioDecoder::new().map_err(|err| NetError::Audio(err.to_string()))?,
            pcm_scratch: vec![0_i16; FRAME_PCM_LEN],
            silence: vec![0_i16; FRAME_PCM_LEN],
        })
    }

    pub fn insert_datagram(&mut self, datagram: &[u8], now_us: i64) -> Result<()> {
        let frame = parse_audio_frame(datagram)?;
        self.jitter.insert(frame.seq, frame.payload, now_us);
        Ok(())
    }

    pub fn pop_playout(&mut self) -> &[i16] {
        let (result, packet) = self.jitter.pop();
        match (result, packet) {
            (PopResult::Packet, Some(packet)) => {
                match self.decoder.decode_frame(&packet, &mut self.pcm_scratch) {
                    Ok(samples) if samples == FRAME_SAMPLES => &self.pcm_scratch[..FRAME_PCM_LEN],
                    _ => &self.silence[..],
                }
            }
            _ => &self.silence[..],
        }
    }

    pub fn jitter_us(&self) -> u32 {
        self.jitter.jitter_us()
    }
}

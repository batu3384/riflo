use opus_pure::{Application, OpusDecoder, OpusEncoder};

use crate::{AudioError, Result};

pub const SAMPLE_RATE: u32 = 48_000;
pub const CHANNELS: usize = 2;
pub const FRAME_MS: u32 = 20;
pub const FRAME_SAMPLES: usize = (SAMPLE_RATE as usize) * (FRAME_MS as usize) / 1000;
pub const FRAME_PCM_LEN: usize = FRAME_SAMPLES * CHANNELS;
pub const MAX_PACKET_BYTES: usize = 1500;

pub struct AudioEncoder {
    inner: OpusEncoder,
}

impl AudioEncoder {
    pub fn new() -> Result<Self> {
        let inner = OpusEncoder::new(
            SAMPLE_RATE as i32,
            CHANNELS,
            Application::RestrictedLowDelay,
        )?;
        Ok(Self { inner })
    }

    pub fn encode_frame(&mut self, pcm: &[i16], output: &mut [u8]) -> Result<usize> {
        if pcm.len() != FRAME_PCM_LEN {
            return Err(AudioError::InvalidConfig("pcm frame length mismatch"));
        }
        Ok(self.inner.encode_s16(pcm, FRAME_SAMPLES, output)?)
    }
}

pub struct AudioDecoder {
    inner: OpusDecoder,
}

impl AudioDecoder {
    pub fn new() -> Result<Self> {
        let inner = OpusDecoder::new(SAMPLE_RATE as i32, CHANNELS)?;
        Ok(Self { inner })
    }

    pub fn decode_frame(&mut self, packet: &[u8], pcm_out: &mut [i16]) -> Result<usize> {
        if pcm_out.len() < FRAME_PCM_LEN {
            return Err(AudioError::OutputBufferTooSmall);
        }
        Ok(self.inner.decode_s16(packet, FRAME_SAMPLES, pcm_out)?)
    }
}

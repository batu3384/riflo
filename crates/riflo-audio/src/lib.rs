#![forbid(unsafe_code)]

mod codec;
mod error;
mod jitter;

pub use codec::{
    AudioDecoder, AudioEncoder, CHANNELS, FRAME_MS, FRAME_PCM_LEN, FRAME_SAMPLES, MAX_PACKET_BYTES,
    SAMPLE_RATE,
};
pub use error::{AudioError, Result};
pub use jitter::{JitterBuffer, JitterBufferConfig, PopResult};

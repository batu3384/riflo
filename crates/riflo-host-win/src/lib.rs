#[cfg(windows)]
mod capture;
#[cfg(windows)]
mod encode;
mod error;

#[cfg(windows)]
pub use capture::{AcquiredFrame, DxgiCapture, DxgiFrameInfo};
#[cfg(windows)]
pub use encode::{EncodedOutput, EncoderConfig, MftEncoder};
pub use error::{HostError, Result};

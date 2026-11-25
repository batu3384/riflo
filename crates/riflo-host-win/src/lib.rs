#[cfg(windows)]
mod capture;
#[cfg(windows)]
mod decode;
#[cfg(windows)]
mod encode;
#[cfg(windows)]
mod render;
mod error;
pub mod wire;

#[cfg(windows)]
pub use capture::{AcquiredFrame, DxgiCapture, DxgiFrameInfo};
#[cfg(windows)]
pub use decode::{DecodedFrame, MftDecoder};
#[cfg(windows)]
pub use encode::{EncodedOutput, EncoderConfig, MftEncoder};
#[cfg(windows)]
pub use render::D3D11Renderer;
pub use error::{HostError, Result};
pub use wire::length_prefixed_to_annexb;

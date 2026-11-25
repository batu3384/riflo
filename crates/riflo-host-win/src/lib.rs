#[cfg(windows)]
mod capture;
#[cfg(windows)]
mod decode;
#[cfg(windows)]
mod encode;
#[cfg(windows)]
mod render;
#[cfg(windows)]
mod audio;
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
#[cfg(windows)]
pub use audio::{WasapiLoopbackCapture, WasapiRender};
pub use error::{HostError, Result};
pub use wire::length_prefixed_to_annexb;

#[cfg(windows)]
mod capture;
mod error;

#[cfg(windows)]
pub use capture::{AcquiredFrame, DxgiCapture, DxgiFrameInfo};
pub use error::{HostError, Result};

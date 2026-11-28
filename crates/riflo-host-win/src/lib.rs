#[cfg(windows)]
mod capture;
#[cfg(windows)]
mod convert;
#[cfg(windows)]
mod decode;
#[cfg(windows)]
mod encode;
#[cfg(windows)]
mod render;
#[cfg(windows)]
mod audio;
#[cfg(windows)]
mod inject;
#[cfg(windows)]
mod clipboard;
#[cfg(windows)]
mod cursor;
#[cfg(all(windows, feature = "net-session"))]
mod session;
mod audio_frame;
mod error;
mod timing;
pub mod wire;

#[cfg(windows)]
pub use capture::{AcquiredFrame, DxgiCapture, DxgiFrameInfo};
#[cfg(feature = "net-session")]
pub use capture::enumerate_outputs;
#[cfg(windows)]
pub use convert::Nv12Converter;
#[cfg(windows)]
pub use decode::{DecodeCodec, DecodedFrame, MftDecoder};
#[cfg(windows)]
pub use encode::{EncodedOutput, EncoderConfig, MftEncoder};
#[cfg(windows)]
pub use render::D3D11Renderer;
#[cfg(windows)]
pub use audio::{WasapiLoopbackCapture, WasapiMicCapture, WasapiRender};
#[cfg(windows)]
pub use inject::InputInjector;
#[cfg(windows)]
pub use clipboard::{ClipboardContent, ClipboardSync};
#[cfg(windows)]
pub use cursor::{CursorShapeCapture, CursorTracker};
#[cfg(all(windows, feature = "net-session"))]
pub use session::{
    CaptureLoopConfig, InjectionBridge, MftEncoderControl, clipboard_apply_callback,
    run_capture_loop, run_clipboard_loop,
};
#[cfg(all(windows, feature = "net-session"))]
pub use cursor::run_cursor_loop;
pub use error::{HostError, Result};
pub use wire::length_prefixed_to_annexb;

pub mod diag;

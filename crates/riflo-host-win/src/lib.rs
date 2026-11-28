#[cfg(windows)]
mod audio;
mod audio_frame;
#[cfg(windows)]
mod autostart;
#[cfg(windows)]
mod capture;
#[cfg(windows)]
mod clipboard;
#[cfg(windows)]
mod convert;
#[cfg(windows)]
mod cursor;
#[cfg(windows)]
mod decode;
#[cfg(windows)]
mod encode;
mod error;
#[cfg(windows)]
mod inject;
#[cfg(windows)]
mod power;
#[cfg(windows)]
mod render;
#[cfg(all(windows, feature = "net-session"))]
mod session;
#[cfg(windows)]
mod shield;
mod timing;
pub mod wire;

#[cfg(windows)]
pub use audio::{WasapiLoopbackCapture, WasapiMicCapture, WasapiRender};
#[cfg(windows)]
pub use autostart::{is_enabled as autostart_is_enabled, set_enabled as autostart_set_enabled};
#[cfg(all(windows, feature = "net-session"))]
pub use capture::enumerate_outputs;
#[cfg(windows)]
pub use capture::{AcquiredFrame, DxgiCapture, DxgiFrameInfo};
#[cfg(windows)]
pub use clipboard::{ClipboardContent, ClipboardSync};
#[cfg(windows)]
pub use convert::Nv12Converter;
#[cfg(all(windows, feature = "net-session"))]
pub use cursor::run_cursor_loop;
#[cfg(windows)]
pub use cursor::{CursorShapeCapture, CursorTracker};
#[cfg(windows)]
pub use decode::{DecodeCodec, DecodedFrame, MftDecoder};
#[cfg(windows)]
pub use encode::{EncodedOutput, EncoderConfig, MftEncoder};
pub use error::{HostError, Result};
#[cfg(windows)]
pub use inject::InputInjector;
#[cfg(windows)]
pub use power::set_session_keep_awake;
#[cfg(windows)]
pub use render::D3D11Renderer;
#[cfg(all(windows, feature = "net-session"))]
pub use session::{
    CaptureLoopConfig, InjectionBridge, MftEncoderControl, clipboard_apply_callback,
    clipboard_apply_callback_gated, run_capture_loop, run_clipboard_loop, run_clipboard_loop_gated,
};
#[cfg(windows)]
pub use shield::{hide as privacy_shield_hide, show as privacy_shield_show};
pub use wire::length_prefixed_to_annexb;

pub mod diag;

use thiserror::Error;

#[derive(Debug, Error)]
pub enum HostError {
    #[error("Direct3D11 device creation failed: {0}")]
    DeviceCreation(String),
    #[error("no DXGI output found on adapter {0}")]
    NoOutput(u32),
    #[error("output duplication failed: {0}")]
    DuplicationFailed(String),
    #[error("frame acquire failed: {0}")]
    AcquireFailed(String),
    #[error("frame acquire timeout")]
    AcquireTimeout,
    #[error("no frame is currently held")]
    NoFrameHeld,
    #[error("texture copy failed: {0}")]
    TextureCopy(String),
    #[error("invalid capture configuration: {0}")]
    InvalidConfig(&'static str),
    #[error("input injection failed: sent {sent}/{expected} inputs")]
    InputInjectionFailed { expected: usize, sent: usize },
    #[error("clipboard error: {0}")]
    Clipboard(String),
    #[error("privacy shield error: {0}")]
    Shield(String),
    #[error("autostart registry error: {0}")]
    Autostart(String),
}

pub type Result<T> = std::result::Result<T, HostError>;

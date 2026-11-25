use thiserror::Error;

#[derive(Debug, Error)]
pub enum AudioError {
    #[error("opus error: {0}")]
    Opus(String),
    #[error("invalid frame configuration: {0}")]
    InvalidConfig(&'static str),
    #[error("output buffer too small")]
    OutputBufferTooSmall,
}

impl From<opus_pure::Error> for AudioError {
    fn from(err: opus_pure::Error) -> Self {
        Self::Opus(err.to_string())
    }
}

pub type Result<T> = std::result::Result<T, AudioError>;

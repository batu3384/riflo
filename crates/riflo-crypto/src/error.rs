use thiserror::Error;

#[derive(Debug, Error)]
pub enum CryptoError {
    #[error("operating system randomness failed: {0}")]
    Randomness(#[from] getrandom::Error),
    #[error("invalid key length: expected {expected} bytes, got {actual} bytes")]
    InvalidKeyLength { expected: usize, actual: usize },
    #[error("invalid Ed25519 public key data")]
    InvalidKeyData,
    #[error("Ed25519 signature verification failed")]
    SignatureVerificationFailed,
    #[error("secure key store error: {0}")]
    Keyring(String),
    #[error("secure key store state is poisoned")]
    StorePoisoned,
    #[error("invalid key store configuration: {0}")]
    InvalidConfiguration(&'static str),
    #[error("invalid pairing PIN format")]
    InvalidPinFormat,
    #[error("invalid PIN lifetime")]
    InvalidPinLifetime,
    #[error("system time is before UNIX epoch")]
    SystemTimeBeforeUnixEpoch,
}

pub type Result<T> = std::result::Result<T, CryptoError>;

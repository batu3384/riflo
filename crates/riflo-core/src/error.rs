use riflo_protocol::ProtocolError;
use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum CoreError {
    #[error(transparent)]
    Protocol(#[from] ProtocolError),
    #[error("frame too large for reassembly slot: {len} bytes, slot capacity {capacity}")]
    FrameTooLarge { len: usize, capacity: usize },
    #[error("fragment does not match tracked frame metadata")]
    FragmentMetadataMismatch,
    #[error("reassembly slot is occupied by another frame")]
    SlotOccupied,
    #[error("unknown reassembly slot {0}")]
    UnknownSlot(usize),
    #[error("frame payload must not be empty")]
    EmptyFrame,
    #[error("fragment payload capacity must be positive")]
    InvalidFragmentCapacity,
    #[error("invalid session transition from {from} to {to}")]
    InvalidSessionTransition {
        from: &'static str,
        to: &'static str,
    },
    #[error("cursor bitmap dimensions exceed cache limits")]
    CursorBitmapTooLarge,
    #[error("cursor cache is full and entry is not cached")]
    CursorCacheMiss(u64),
}

pub type Result<T> = std::result::Result<T, CoreError>;

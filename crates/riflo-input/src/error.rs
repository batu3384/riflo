use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum InputError {
    #[error("unknown keycode: {0}")]
    UnknownKeycode(u16),
    #[error("unknown usage id: {0:#x}")]
    UnknownUsageId(u32),
}

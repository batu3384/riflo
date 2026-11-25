#![forbid(unsafe_code)]

mod error;
pub mod macos;
mod remap;
pub mod usage;
pub mod windows;

pub use error::InputError;
pub use remap::{ClientOs, HostOs, RemapEngine, RemapMode, TranslatedKey};

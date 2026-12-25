//! Audio pipeline: EnergyVAD with noise escape, WAV/PCM helpers, and STT clients.

pub mod stt;
pub mod vad;

pub use vad::{EnergyVAD, VADEvent, rms_dbfs};

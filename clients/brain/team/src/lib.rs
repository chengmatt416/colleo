//! Colleo virtual colleagues: macOS sandbox-exec lock and environment sanitization.

pub mod lock;

pub use lock::{SANDBOX_EXEC, child_env, locked_argv, profile};

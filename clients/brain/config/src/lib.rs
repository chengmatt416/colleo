//! Colleo configuration, security policy store, model picks, per-app notes,
//! egress validation, and stale control-socket cleanup.

pub mod app_notes;
pub mod config;
pub mod egress;
pub mod first_model;
pub mod policy_store;
pub mod sockets;

pub use config::{Config, ConfigError, check_base_url, is_loopback, split_spec};
pub use policy_store::{PolicyKeyring, PolicyTamperError, RuntimeConfig, SecurityPolicyStore};

//! Colleo browser rules, engine selector (WebKit default on <=8GB Macs), and tab transfer sanitization.

pub mod engine;
pub mod rules;

pub use engine::{CHROMIUM, EngineSelection, OFF, WEBKIT, select_engine};

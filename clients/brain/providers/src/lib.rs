//! Streaming model providers, typed deciders, catalogs, update verification, CLI account probes, and Dexter pointer lane.

pub mod accounts;
pub mod catalog;
pub mod cli_agents;
pub mod decide;
pub mod decide_ext;
pub mod gestures;
pub mod openai_responses;
pub mod point;
pub mod sse;
pub mod types;
pub mod update;

pub use types::{Delta, Frame, Message, Provider, ProviderError, StreamTiming};

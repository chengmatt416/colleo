//! Colleo sandbox rooms: Unix-socket egress door proxy blocking loopback/LAN/metadata/DNS-rebinding.

pub mod door;

pub use door::{CLOSED, Door, LOCAL, OPEN, USUAL_HOSTS, check_allowed, is_public_ip};

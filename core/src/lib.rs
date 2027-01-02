//! Messaging engine shared by the iOS and Android apps.
//!
//! The engine does no I/O. The app feeds it time, Bluetooth link events and
//! relay responses, and carries out what it returns. That keeps radio code in
//! Swift and Kotlin, and lets everything here be tested without phones.

pub mod attachment;
pub mod crypto;
pub mod engine;
pub mod help;
pub mod hex;
pub mod link;
pub mod names;
pub mod nostr;
pub mod packet;
pub mod router;
pub mod satellite;
pub mod scan;
pub mod vault;

pub use engine::{Body, Engine, Event, Letter, Net, Reach};

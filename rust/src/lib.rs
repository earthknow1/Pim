//! Text-only engine. OS permissions, keyboard sources and text replacement belong to the host.
#![deny(unsafe_op_in_unsafe_fn)]

pub mod ffi;
pub mod layout;
pub mod model;

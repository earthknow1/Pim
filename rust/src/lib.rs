//! Text-only engine. OS permissions, keyboard sources and text replacement belong to the host.
#![deny(unsafe_op_in_unsafe_fn)]
// A panic would cross into Swift, and an output line could carry typed text. See clippy.toml too.
#![warn(
    clippy::undocumented_unsafe_blocks,
    clippy::missing_safety_doc,
    clippy::unwrap_used,
    clippy::panic,
    clippy::todo,
    clippy::unimplemented,
    clippy::exit,
    clippy::mem_forget,
    clippy::dbg_macro,
    clippy::print_stdout,
    clippy::print_stderr
)]

pub mod ffi;
pub mod layout;
pub mod layout_engine_ffi;
pub mod model;

//! Crash-safe filesystem helpers (upstream #193 usage.json semantics).
mod atomic_json;

pub use atomic_json::{read_json_lenient, write_json_atomic};
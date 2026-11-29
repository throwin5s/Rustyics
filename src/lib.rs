//! Rustyics core.
//!
//! The macOS app in `apple/` owns the window, the glass and the audio
//! transport. Everything that is plain data lives here: waveform peaks,
//! lyric timing and the `.lrc` file format. [`ffi`] is the only module the
//! Swift side calls, and nothing in it is allowed to unwind across the
//! boundary.

mod ffi;
pub mod lrc;
pub mod peaks;

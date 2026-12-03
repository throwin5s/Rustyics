//! The sheet and the two JSON files Rustyics writes.
//!
//! The field names match the macOS app's `Codable` structs, so a project saved
//! on either platform opens on the other.

use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct LyricLine {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start: Option<f64>,
}

static NEXT_ID: AtomicU64 = AtomicU64::new(1);

pub fn new_id() -> String {
    let count = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|time| time.as_nanos())
        .unwrap_or(0);
    format!("{nanos:x}-{count:x}")
}

impl LyricLine {
    pub fn new(text: impl Into<String>) -> Self {
        Self {
            id: new_id(),
            text: text.into(),
            start: None,
        }
    }
}

/// Gives lines made by an older or foreign file a stable identity.
pub fn ensure_ids(lines: &mut [LyricLine]) {
    for line in lines {
        if line.id.is_empty() {
            line.id = new_id();
        }
    }
}

fn version_one() -> u32 {
    1
}

/// `project.json` inside a `.rustyics` folder.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProjectFile {
    #[serde(default = "version_one")]
    pub version: u32,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bpm: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub musical_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub first_beat: Option<f64>,
    #[serde(default)]
    pub offset_ms: i64,
    /// The Mac's ideas pad. Windows has no editor for it, but it carries the
    /// text through a save so a sheet does not lose it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_file: Option<String>,
    #[serde(default)]
    pub playhead: f64,
    #[serde(default)]
    pub lines: Vec<LyricLine>,
}

impl Default for ProjectFile {
    fn default() -> Self {
        Self {
            version: 1,
            title: String::new(),
            artist: String::new(),
            bpm: None,
            musical_key: None,
            first_beat: None,
            offset_ms: 0,
            notes: None,
            audio_file: None,
            playhead: 0.0,
            lines: Vec::new(),
        }
    }
}

/// `session.json`: the unsaved working state, kept so quitting loses nothing.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionFile {
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bpm: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub musical_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub first_beat: Option<f64>,
    #[serde(default)]
    pub offset_ms: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project_path: Option<String>,
    #[serde(default)]
    pub playhead: f64,
    #[serde(default)]
    pub lines: Vec<LyricLine>,
}

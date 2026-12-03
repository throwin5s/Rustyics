//! Project folders and session recovery for the Windows app.

use crate::model::{ensure_ids, ProjectFile, SessionFile};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub struct OpenedProject {
    pub project: ProjectFile,
}

/// Reads `<folder>/project.json`. The beat is resolved by the caller, since it
/// may be missing without making the sheet unreadable.
pub fn read_project(folder: &Path) -> Result<OpenedProject, String> {
    let file = folder.join("project.json");
    let text = fs::read_to_string(&file).map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            format!(
                "{} is not a Rustyics project: it has no project.json.",
                folder.display()
            )
        } else {
            format!("Could not open {}: {error}", file.display())
        }
    })?;
    let mut project: ProjectFile = serde_json::from_str(&text).map_err(|error| {
        format!(
            "{} has a project.json that cannot be read: {error}",
            folder.display()
        )
    })?;
    ensure_ids(&mut project.lines);
    Ok(OpenedProject { project })
}

/// Reads a text file the way people saved it: UTF-8, the UTF-16 a Windows
/// editor writes, or the legacy 8-bit page old `.lrc` files use.
pub fn read_text(path: &Path) -> Result<String, String> {
    let bytes =
        fs::read(path).map_err(|error| format!("Could not open {}: {error}", path.display()))?;
    Ok(decode_text(&bytes))
}

fn decode_text(bytes: &[u8]) -> String {
    if bytes.starts_with(&[0xFF, 0xFE]) {
        return utf16(&bytes[2..], false);
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        return utf16(&bytes[2..], true);
    }
    std::str::from_utf8(bytes)
        .map(|text| text.to_owned())
        .unwrap_or_else(|_| windows_1252(bytes))
}

/// The UTF-16 payload of a file whose byte-order mark has already been skipped.
fn utf16(bytes: &[u8], big_endian: bool) -> String {
    let units: Vec<u16> = bytes
        .chunks_exact(2)
        .map(|pair| {
            if big_endian {
                u16::from_be_bytes([pair[0], pair[1]])
            } else {
                u16::from_le_bytes([pair[0], pair[1]])
            }
        })
        .collect();
    String::from_utf16_lossy(&units)
}

/// The 8-bit page Windows writes when a file is not Unicode. Most bytes map to
/// the same code point; 0x80..0x9F holds the quotes and dashes lyrics use.
fn windows_1252(bytes: &[u8]) -> String {
    bytes
        .iter()
        .copied()
        .map(|byte| match byte {
            0x80 => '€',
            0x82 => '‚',
            0x83 => 'ƒ',
            0x84 => '„',
            0x85 => '…',
            0x86 => '†',
            0x87 => '‡',
            0x88 => 'ˆ',
            0x89 => '‰',
            0x8A => 'Š',
            0x8B => '‹',
            0x8C => 'Œ',
            0x8E => 'Ž',
            0x91 => '‘',
            0x92 => '’',
            0x93 => '“',
            0x94 => '”',
            0x95 => '•',
            0x96 => '–',
            0x97 => '—',
            0x98 => '˜',
            0x99 => '™',
            0x9A => 'š',
            0x9B => '›',
            0x9C => 'œ',
            0x9E => 'ž',
            0x9F => 'Ÿ',
            other => other as char,
        })
        .collect()
}

/// Writes `project.json`, `lyrics.lrc` and a copy of the beat into a staging
/// folder, then swaps it into place. A failed save leaves the previous project
/// untouched. Returns the copied beat's path, if one was written.
pub fn write_project(
    folder: &Path,
    mut project: ProjectFile,
    audio: Option<&Path>,
    lrc: Option<String>,
) -> Result<Option<PathBuf>, String> {
    let parent = folder
        .parent()
        .ok_or_else(|| "Choose a folder inside an existing directory.".to_string())?;
    if folder.exists() && !folder.is_dir() {
        return Err(format!(
            "{} is a file, not a project folder.",
            folder.display()
        ));
    }
    fs::create_dir_all(parent)
        .map_err(|error| format!("Could not reach {}: {error}", parent.display()))?;

    let stamp = {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|time| time.as_nanos())
            .unwrap_or(0);
        format!("{}-{nanos}", std::process::id())
    };
    let staging = parent.join(format!(".rustyics-staging-{stamp}"));
    let backup = parent.join(format!(".rustyics-backup-{stamp}"));
    fs::create_dir(&staging)
        .map_err(|error| format!("Could not start a save in {}: {error}", parent.display()))?;

    let result = (|| -> Result<Option<PathBuf>, String> {
        let mut beat = None;
        if let Some(source) = audio {
            let name = source
                .file_name()
                .ok_or_else(|| "The attached audio has no file name.".to_string())?;
            let destination = staging.join(name);
            fs::copy(source, &destination)
                .map_err(|error| format!("Could not copy the beat into the project: {error}"))?;
            project.audio_file = Some(name.to_string_lossy().into_owned());
            beat = Some(folder.join(name));
        }
        let json = serde_json::to_string_pretty(&project)
            .map_err(|error| format!("Could not write project.json: {error}"))?;
        fs::write(staging.join("project.json"), format!("{json}\n"))
            .map_err(|error| format!("Could not write project.json: {error}"))?;
        if let Some(text) = lrc {
            fs::write(staging.join("lyrics.lrc"), text)
                .map_err(|error| format!("Could not write lyrics.lrc: {error}"))?;
        }

        let existed = folder.exists();
        if existed {
            fs::rename(folder, &backup)
                .map_err(|error| format!("Could not replace the old project: {error}"))?;
        }
        match fs::rename(&staging, folder) {
            Ok(()) => {
                if existed {
                    let _ = fs::remove_dir_all(&backup);
                }
                Ok(beat)
            }
            Err(error) => {
                if existed && fs::rename(&backup, folder).is_err() {
                    return Err(format!(
                        "Save failed and the original project could not be moved back. It is at {}. {error}",
                        backup.display()
                    ));
                }
                Err(format!("Could not save the project: {error}"))
            }
        }
    })();

    if result.is_err() {
        let _ = fs::remove_dir_all(&staging);
    }
    result
}

fn session_folder() -> PathBuf {
    if let Ok(appdata) = std::env::var("APPDATA") {
        PathBuf::from(appdata).join("Rustyics")
    } else if let Ok(home) = std::env::var("HOME") {
        PathBuf::from(home).join(".config").join("Rustyics")
    } else {
        PathBuf::from(".rustyics")
    }
}

pub fn load_session() -> Option<SessionFile> {
    let text = fs::read_to_string(session_folder().join("session.json")).ok()?;
    let mut session: SessionFile = serde_json::from_str(&text).ok()?;
    ensure_ids(&mut session.lines);
    Some(session)
}

pub fn save_session(session: &SessionFile) -> Result<(), String> {
    let folder = session_folder();
    fs::create_dir_all(&folder)
        .map_err(|error| format!("Could not create {}: {error}", folder.display()))?;
    let json = serde_json::to_string(session)
        .map_err(|error| format!("Could not write the session: {error}"))?;
    fs::write(folder.join("session.json"), json)
        .map_err(|error| format!("Could not write the session: {error}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::LyricLine;

    fn scratch() -> PathBuf {
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let count = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|time| time.as_nanos())
            .unwrap_or(0);
        let folder = std::env::temp_dir().join(format!(
            "rustyics-test-{}-{nanos}-{count}",
            std::process::id()
        ));
        fs::create_dir_all(&folder).unwrap();
        folder
    }

    #[test]
    fn reads_a_mac_project() {
        let folder = scratch();
        let json = r#"{"version":1,"title":"Song","artist":"Singer","bpm":"128.5","musicalKey":"F# minor","firstBeat":1.25,"offsetMs":0,"audioFile":"beat.mp3","playhead":0,"lines":[{"id":"A","text":"hello","start":12.34},{"id":"B","text":"untimed"}]}"#;
        fs::write(folder.join("project.json"), json).unwrap();
        let opened = read_project(&folder).unwrap();
        assert_eq!(opened.project.audio_file.as_deref(), Some("beat.mp3"));
        assert_eq!(opened.project.bpm.as_deref(), Some("128.5"));
        assert_eq!(opened.project.musical_key.as_deref(), Some("F# minor"));
        assert_eq!(opened.project.first_beat, Some(1.25));
        assert_eq!(opened.project.lines[0].start, Some(12.34));
        assert_eq!(opened.project.lines[1].start, None);
        let _ = fs::remove_dir_all(&folder);
    }

    #[test]
    fn keeps_the_mac_notes_and_line_ids_through_a_save() {
        let folder = scratch();
        let project_folder = folder.join("Shared.rustyics");
        fs::create_dir_all(&project_folder).unwrap();
        fs::write(
            project_folder.join("project.json"),
            include_str!("../../fixtures/project.json"),
        )
        .unwrap();
        let opened = read_project(&project_folder).unwrap();
        assert_eq!(opened.project.notes.as_deref(), Some("a hook to keep"));
        assert_eq!(opened.project.lines[0].id, "19a2f0c3b4d5e-1");
        assert_eq!(
            opened.project.lines[1].id,
            "A1B2C3D4-1111-2222-3333-444455556666"
        );

        write_project(
            &project_folder,
            opened.project,
            None,
            Some("[00:12.34] a line made on Windows\n".into()),
        )
        .unwrap();
        let reread = read_project(&project_folder).unwrap();
        assert_eq!(reread.project.notes.as_deref(), Some("a hook to keep"));
        assert_eq!(reread.project.lines[0].id, "19a2f0c3b4d5e-1");
        assert_eq!(
            reread.project.lines[1].id,
            "A1B2C3D4-1111-2222-3333-444455556666"
        );
        let _ = fs::remove_dir_all(&folder);
    }

    #[test]
    fn reads_utf16_in_either_byte_order() {
        let little = [
            0xFF, 0xFE, b'[', 0, b'0', 0, b'1', 0, b']', 0, b' ', 0, b'x', 0,
        ];
        assert_eq!(decode_text(&little), "[01] x");
        let big = [
            0xFE, 0xFF, 0, b'[', 0, b'0', 0, b'1', 0, b']', 0, b' ', 0, b'x',
        ];
        assert_eq!(decode_text(&big), "[01] x");
        // A trailing odd byte is dropped rather than failing the file.
        assert_eq!(decode_text(&[0xFF, 0xFE, b'a', 0, b'b']), "a");
    }

    #[test]
    fn reads_a_legacy_windows_encoded_lyric_file() {
        let folder = scratch();
        let path = folder.join("lyrics.lrc");
        fs::write(&path, b"[00:01.00] caf\xe9\r\n").unwrap();
        assert_eq!(read_text(&path).unwrap().trim(), "[00:01.00] café");
        let _ = fs::remove_dir_all(&folder);
    }

    #[test]
    fn saving_twice_replaces_the_folder_and_keeps_the_beat() {
        let folder = scratch();
        let project_folder = folder.join("Song.rustyics");
        let beat = folder.join("beat.wav");
        fs::write(&beat, b"not really audio").unwrap();
        let project = ProjectFile {
            title: "Song".into(),
            bpm: Some("120".into()),
            first_beat: Some(0.5),
            lines: vec![LyricLine {
                id: "A".into(),
                text: "one".into(),
                start: Some(1.0),
            }],
            ..Default::default()
        };
        let copied = write_project(
            &project_folder,
            project.clone(),
            Some(&beat),
            Some("[00:01.00] one\n".into()),
        )
        .unwrap()
        .unwrap();
        assert!(copied.is_file());
        let first = read_project(&project_folder).unwrap().project;
        assert_eq!(first.bpm.as_deref(), Some("120"));
        assert_eq!(first.audio_file.as_deref(), Some("beat.wav"));

        let mut second = project;
        second.bpm = Some("124".into());
        write_project(
            &project_folder,
            second,
            Some(&copied),
            Some("[00:01.00] one\n".into()),
        )
        .unwrap();
        let reread = read_project(&project_folder).unwrap().project;
        assert_eq!(reread.bpm.as_deref(), Some("124"));
        assert_eq!(reread.lines[0].text, "one");
        assert!(project_folder.join("lyrics.lrc").is_file());
        let _ = fs::remove_dir_all(&folder);
    }
}

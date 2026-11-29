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
            format!("{} is not a Rustyics project: it has no project.json.", folder.display())
        } else {
            format!("Could not open {}: {error}", file.display())
        }
    })?;
    let mut project: ProjectFile = serde_json::from_str(&text)
        .map_err(|error| format!("{} has a project.json that cannot be read: {error}", folder.display()))?;
    ensure_ids(&mut project.lines);
    Ok(OpenedProject { project })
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
        return Err(format!("{} is a file, not a project folder.", folder.display()));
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
    fn saving_twice_replaces_the_folder_and_keeps_the_beat() {
        let folder = scratch();
        let project_folder = folder.join("Song.rustyics");
        let beat = folder.join("beat.wav");
        fs::write(&beat, b"not really audio").unwrap();
        let project = ProjectFile {
            title: "Song".into(),
            bpm: Some("120".into()),
            first_beat: Some(0.5),
            lines: vec![LyricLine { id: "A".into(), text: "one".into(), start: Some(1.0) }],
            ..Default::default()
        };
        let copied = write_project(&project_folder, project.clone(), Some(&beat), Some("[00:01.00] one\n".into()))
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

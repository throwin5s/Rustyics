//! Rustyics for Windows.
//!
//! Attach a beat, write the sheet, stamp lines with the playhead, and export a
//! `.lrc`. The waveform, timing math and LRC format come from the same Rust
//! core the macOS app uses; this file is the window and the transport.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod analysis;
mod audio;
mod model;
mod project;
mod update;

use analysis::Analysis;
use model::{LyricLine, ProjectFile, SessionFile};
use rustyics_core::lrc;
use std::path::PathBuf;
use std::sync::mpsc::{channel, Receiver, TryRecvError};
use std::sync::Arc;
use std::time::{Duration, Instant};

use eframe::egui::{
    self, Align, Align2, Color32, FontFamily, FontId, Key, Layout, Margin, RichText, Stroke,
    TextStyle,
};

const ACCENT: Color32 = Color32::from_rgb(140, 199, 255);
const MUTED: Color32 = Color32::from_rgb(160, 168, 190);
const BG: Color32 = Color32::from_rgb(10, 12, 22);
const CARD: Color32 = Color32::from_rgb(20, 24, 40);
const EDGE: Color32 = Color32::from_rgb(44, 50, 72);

fn main() -> eframe::Result<()> {
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([1200.0, 800.0])
            .with_min_inner_size([980.0, 620.0])
            .with_title("Rustyics"),
        ..Default::default()
    };
    eframe::run_native(
        "Rustyics",
        options,
        Box::new(|cc| Ok(Box::new(App::new(cc)))),
    )
}

#[derive(Clone)]
enum Confirm {
    AutoTime,
    ClearTimes,
    Import(PathBuf),
    ExportUntimed,
    OpenAnother,
}

enum RowAction {
    Stamp(usize),
    Seek(f64),
    SetTime(usize, f64),
    ClearTime(usize),
    Delete(usize),
    EditTime(usize),
    AddAfter(usize),
}

struct App {
    player: Option<audio::Player>,
    track: Option<Arc<audio::Track>>,
    peaks: Vec<f32>,
    audio_path: Option<PathBuf>,
    loading: bool,
    load_rx: Option<Receiver<(u64, PathBuf, Result<audio::Loaded, String>)>>,
    load_token: u64,
    pending_seek: Option<f64>,
    duration: f64,
    playhead: f64,
    was_playing: bool,
    loop_start: Option<f64>,
    loop_end: Option<f64>,

    title: String,
    artist: String,
    bpm: String,
    musical_key: String,
    /// The Mac's ideas pad. Windows has no editor for it, but it carries the
    /// text through a save.
    notes: String,
    first_beat: Option<f64>,
    offset_ms: i64,
    lines: Vec<LyricLine>,
    project_path: Option<PathBuf>,

    analysis: Option<Analysis>,
    analyzing: bool,
    analysis_rx: Option<Receiver<(u64, Analysis)>>,
    analysis_token: u64,

    taps: Vec<Instant>,
    tab: u8,
    follow: bool,
    focus_line: Option<String>,
    editing_time: Option<(String, String)>,
    confirm: Option<Confirm>,
    error: Option<String>,
    show_guide: bool,

    dirty: bool,
    last_change: Option<Instant>,
    undo: Vec<Vec<LyricLine>>,

    /// The newest release on GitHub, once the check in the background answers.
    update: Option<Result<Option<update::Release>, String>>,
    update_rx: Option<Receiver<Result<Option<update::Release>, String>>>,
    show_about: bool,
}

impl App {
    fn new(cc: &eframe::CreationContext<'_>) -> Self {
        configure(&cc.egui_ctx);
        let (player, player_error) = match audio::Player::new() {
            Ok(player) => (Some(player), None),
            Err(message) => (
                None,
                Some(format!("Audio output is unavailable: {message}")),
            ),
        };
        let mut app = Self {
            player,
            track: None,
            peaks: Vec::new(),
            audio_path: None,
            loading: false,
            load_rx: None,
            load_token: 0,
            pending_seek: None,
            duration: 0.0,
            playhead: 0.0,
            was_playing: false,
            loop_start: None,
            loop_end: None,
            title: String::new(),
            artist: String::new(),
            bpm: String::new(),
            musical_key: String::new(),
            notes: String::new(),
            first_beat: None,
            offset_ms: 0,
            lines: Vec::new(),
            project_path: None,
            analysis: None,
            analyzing: false,
            analysis_rx: None,
            analysis_token: 0,
            taps: Vec::new(),
            tab: 0,
            follow: true,
            focus_line: None,
            editing_time: None,
            confirm: None,
            error: player_error,
            show_guide: false,
            dirty: false,
            last_change: None,
            undo: Vec::new(),
            update: None,
            update_rx: None,
            show_about: false,
        };
        app.restore_session();
        // A quiet check at launch: a newer build turns into a button in the
        // header, and a failed one says nothing at all.
        app.check_updates();
        app
    }

    // MARK: - State

    fn beat_length(&self) -> Option<f64> {
        self.bpm
            .trim()
            .parse::<f64>()
            .ok()
            .filter(|value| value.is_finite() && (20.0..=400.0).contains(value))
            .map(|value| 60.0 / value)
    }

    fn timed_count(&self) -> usize {
        self.lines
            .iter()
            .filter(|line| line.start.is_some())
            .count()
    }

    fn untimed_written_count(&self) -> usize {
        self.lines
            .iter()
            .filter(|line| line.start.is_none() && !line.text.trim().is_empty())
            .count()
    }

    fn current_line_index(&self) -> Option<usize> {
        self.lines
            .iter()
            .enumerate()
            .filter(|(_, line)| {
                line.start
                    .is_some_and(|start| start <= self.playhead + 0.05)
            })
            .max_by(|left, right| {
                left.1
                    .start
                    .partial_cmp(&right.1.start)
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .map(|(index, _)| index)
    }

    fn project_stem(&self) -> String {
        let title = self.title.trim();
        if title.is_empty() {
            "Untitled".to_string()
        } else {
            title.to_string()
        }
    }

    fn notes_to_save(&self) -> Option<String> {
        (!self.notes.is_empty()).then(|| self.notes.clone())
    }

    fn mark_dirty(&mut self) {
        self.dirty = true;
        self.last_change = Some(Instant::now());
    }

    fn push_undo(&mut self) {
        self.undo.push(self.lines.clone());
        if self.undo.len() > 50 {
            self.undo.remove(0);
        }
    }

    fn undo(&mut self) {
        if let Some(lines) = self.undo.pop() {
            self.lines = lines;
            self.mark_dirty();
        }
    }

    // MARK: - Sheet edits

    fn set_time(&mut self, index: usize, time: Option<f64>) {
        let target = time.map(|value| (value.max(0.0) * 100.0).round() / 100.0);
        let Some(line) = self.lines.get(index) else {
            return;
        };
        if line.start == target {
            return;
        }
        self.push_undo();
        self.lines[index].start = target;
        self.mark_dirty();
    }

    fn stamp_next(&mut self) {
        if let Some(index) = self.next_untimed_index() {
            self.set_time(index, Some(self.playhead));
        }
    }

    /// Blank rows are skipped: a line with nothing written in it is not what
    /// "stamp the next line" means.
    fn next_untimed_index(&self) -> Option<usize> {
        self.lines
            .iter()
            .position(|line| line.start.is_none() && !line.text.trim().is_empty())
    }

    fn add_line_after(&mut self, after: Option<usize>) {
        let line = LyricLine::new("");
        let id = line.id.clone();
        match after.filter(|index| *index < self.lines.len()) {
            Some(index) => self.lines.insert(index + 1, line),
            None => self.lines.push(line),
        }
        self.focus_line = Some(id);
        self.mark_dirty();
    }

    fn delete_line(&mut self, index: usize) {
        if index >= self.lines.len() {
            return;
        }
        self.push_undo();
        self.lines.remove(index);
        self.mark_dirty();
    }

    fn clear_times(&mut self) {
        if self.timed_count() == 0 {
            return;
        }
        self.push_undo();
        for line in &mut self.lines {
            line.start = None;
        }
        self.mark_dirty();
    }

    fn auto_time(&mut self) {
        let indices: Vec<usize> = self
            .lines
            .iter()
            .enumerate()
            .filter(|(_, line)| !line.text.trim().is_empty())
            .map(|(index, _)| index)
            .collect();
        if indices.is_empty() {
            return;
        }
        let plain = indices
            .iter()
            .map(|index| self.lines[*index].text.as_str())
            .collect::<Vec<_>>()
            .join("\n");
        let end = if self.duration > 1.0 {
            self.duration
        } else {
            indices.len() as f64 * 4.0
        };
        let spaced = lrc::space(&plain, 0.0, end);
        let timed = lrc::parse_doc(&spaced);
        if timed.len() != indices.len() {
            self.error = Some("Could not spread the lines across this track.".to_string());
            return;
        }
        self.push_undo();
        for (slot, index) in indices.iter().enumerate() {
            self.lines[*index].start = timed[slot].start;
        }
        self.mark_dirty();
    }

    fn import_lrc(&mut self, path: &PathBuf) {
        let text = match project::read_text(path) {
            Ok(text) => text,
            Err(message) => {
                self.error = Some(message);
                return;
            }
        };
        let tags = lrc::tags(&text);
        let parsed = lrc::parse_doc(&lrc::from_lrc(&text));
        if parsed.is_empty() {
            self.error = Some(format!("{} has no timed lines in it.", path.display()));
            return;
        }
        self.push_undo();
        self.lines = parsed
            .into_iter()
            .map(|line| LyricLine {
                id: model::new_id(),
                text: line.text,
                start: line.start,
            })
            .collect();
        // The tags the app writes come back: fill empty names, and keep an
        // offset the file carries.
        if self.title.trim().is_empty() {
            if let Some(title) = &tags.title {
                self.title = title.clone();
            }
        }
        if self.artist.trim().is_empty() {
            if let Some(artist) = &tags.artist {
                self.artist = artist.clone();
            }
        }
        if let Some(offset) = tags.offset_ms {
            self.offset_ms = offset;
        }
        self.mark_dirty();
    }

    fn lrc_text(&self) -> String {
        let lines: Vec<lrc::Line> = self
            .lines
            .iter()
            .map(|line| lrc::Line {
                start: line.start,
                text: line.text.clone(),
            })
            .collect();
        lrc::to_lrc(&lines, &self.title, &self.artist, self.offset_ms)
    }

    fn export_lrc(&mut self) {
        if self.timed_count() == 0 {
            self.error = Some("Add a timestamp before exporting.".to_string());
            return;
        }
        if self.untimed_written_count() > 0 {
            self.confirm = Some(Confirm::ExportUntimed);
            return;
        }
        self.write_lrc();
    }

    fn write_lrc(&mut self) {
        let name = format!(
            "{}.lrc",
            if self.title.trim().is_empty() {
                "Lyrics"
            } else {
                self.title.trim()
            }
        );
        let Some(path) = rfd::FileDialog::new()
            .set_title("Export lyrics")
            .set_file_name(name)
            .add_filter("LRC lyrics", &["lrc"])
            .save_file()
        else {
            return;
        };
        if let Err(error) = std::fs::write(&path, self.lrc_text()) {
            self.error = Some(format!("Could not write {}: {error}", path.display()));
        }
    }

    // MARK: - Files

    fn choose_audio(&mut self) {
        if let Some(path) = rfd::FileDialog::new()
            .set_title("Attach audio")
            .add_filter("Audio", &["mp3", "wav", "flac", "ogg", "aac"])
            .pick_file()
        {
            self.begin_attach(path, true, None);
        }
    }

    fn begin_attach(&mut self, path: PathBuf, reset_marker: bool, seek_to: Option<f64>) {
        self.load_token += 1;
        let token = self.load_token;
        self.analysis_token += 1;
        self.analysis = None;
        self.analyzing = false;
        self.analysis_rx = None;
        self.loading = true;
        self.pending_seek = seek_to;
        self.playhead = 0.0;
        self.duration = 0.0;
        self.peaks.clear();
        self.track = None;
        self.audio_path = Some(path.clone());
        self.loop_start = None;
        self.loop_end = None;
        self.was_playing = false;
        if reset_marker {
            self.first_beat = None;
            self.taps.clear();
        }
        if let Some(player) = &mut self.player {
            player.unload();
        }
        let (sender, receiver) = channel();
        self.load_rx = Some(receiver);
        std::thread::spawn(move || {
            let result = audio::decode(&path);
            let _ = sender.send((token, path, result));
        });
        self.persist_session();
    }

    fn poll_load(&mut self) {
        let Some(receiver) = &self.load_rx else {
            return;
        };
        let received = match receiver.try_recv() {
            Ok(value) => Some(value),
            Err(TryRecvError::Empty) => None,
            Err(TryRecvError::Disconnected) => {
                self.load_rx = None;
                self.loading = false;
                return;
            }
        };
        let Some((token, _path, result)) = received else {
            return;
        };
        self.load_rx = None;
        self.loading = false;
        if token != self.load_token {
            return;
        }
        match result {
            Ok(loaded) => {
                self.duration = loaded.track.duration;
                self.peaks = loaded.peaks;
                self.track = Some(loaded.track.clone());
                if let Some(player) = &mut self.player {
                    player.load(loaded.track);
                }
                self.error = None;
                if let Some(warning) = loaded.warning {
                    self.error = Some(warning);
                }
                if self.title.trim().is_empty() {
                    if let Some(name) = self
                        .audio_path
                        .as_ref()
                        .and_then(|path| path.file_stem())
                        .map(|stem| stem.to_string_lossy().into_owned())
                    {
                        self.title = name;
                    }
                }
                self.playhead = 0.0;
                if let Some(target) = self.pending_seek.take() {
                    self.seek(target);
                }
                self.was_playing = false;
                self.persist_session();
            }
            Err(message) => {
                self.error = Some(message);
                self.audio_path = None;
                self.duration = 0.0;
                self.peaks.clear();
                self.track = None;
                self.pending_seek = None;
            }
        }
    }

    fn detach_audio(&mut self) {
        self.load_token += 1;
        self.load_rx = None;
        self.loading = false;
        self.analysis_token += 1;
        self.analysis = None;
        self.analyzing = false;
        self.analysis_rx = None;
        self.pending_seek = None;
        if let Some(player) = &mut self.player {
            player.unload();
        }
        self.track = None;
        self.audio_path = None;
        self.peaks.clear();
        self.duration = 0.0;
        self.playhead = 0.0;
        self.was_playing = false;
        self.loop_start = None;
        self.loop_end = None;
    }

    fn request_open(&mut self) {
        if self.dirty {
            self.confirm = Some(Confirm::OpenAnother);
        } else {
            self.choose_project();
        }
    }

    fn choose_project(&mut self) {
        if let Some(folder) = rfd::FileDialog::new()
            .set_title("Open a Rustyics project folder")
            .pick_folder()
        {
            self.open_project(folder);
        }
    }

    fn open_project(&mut self, folder: PathBuf) {
        let opened = match project::read_project(&folder) {
            Ok(opened) => opened,
            Err(message) => {
                self.error = Some(message);
                return;
            }
        };
        let ProjectFile {
            title,
            artist,
            bpm,
            musical_key,
            notes,
            first_beat,
            offset_ms,
            audio_file,
            playhead,
            lines,
            ..
        } = opened.project;
        self.title = title;
        self.artist = artist;
        self.bpm = bpm.unwrap_or_default();
        self.musical_key = musical_key.unwrap_or_default();
        self.notes = notes.unwrap_or_default();
        self.first_beat = first_beat;
        self.offset_ms = offset_ms;
        self.lines = lines;
        model::ensure_ids(&mut self.lines);
        self.project_path = Some(folder.clone());
        self.dirty = false;
        self.undo.clear();
        self.confirm = None;
        self.tab = 0;
        if let Some(name) = audio_file {
            let beat = folder.join(&name);
            if beat.is_file() {
                self.begin_attach(beat, false, Some(playhead));
            } else {
                self.detach_audio();
                self.error = Some(format!("This project's beat is missing: {name}"));
            }
        } else {
            self.detach_audio();
        }
        self.persist_session();
    }

    fn save_project(&mut self) {
        if let Some(folder) = self.project_path.clone() {
            self.write_project(folder);
            return;
        }
        let name = format!("{}.rustyics", self.project_stem());
        let Some(path) = rfd::FileDialog::new()
            .set_title("Save project")
            .set_file_name(name)
            .add_filter("Rustyics project", &["rustyics"])
            .save_file()
        else {
            return;
        };
        let is_folder_name = path
            .extension()
            .and_then(|extension| extension.to_str())
            .is_some_and(|extension| extension.eq_ignore_ascii_case("rustyics"));
        let folder = if is_folder_name {
            path
        } else {
            path.with_extension("rustyics")
        };
        self.write_project(folder);
    }

    fn write_project(&mut self, folder: PathBuf) {
        let project_file = ProjectFile {
            version: 1,
            title: self.title.clone(),
            artist: self.artist.clone(),
            bpm: (!self.bpm.trim().is_empty()).then(|| self.bpm.trim().to_string()),
            musical_key: (!self.musical_key.trim().is_empty())
                .then(|| self.musical_key.trim().to_string()),
            notes: self.notes_to_save(),
            first_beat: self.first_beat,
            offset_ms: self.offset_ms,
            audio_file: None,
            playhead: self.playhead,
            lines: self.lines.clone(),
        };
        match project::write_project(
            &folder,
            project_file,
            self.audio_path.as_deref(),
            Some(self.lrc_text()),
        ) {
            Ok(beat) => {
                if let Some(beat) = beat {
                    self.audio_path = Some(beat);
                }
                self.project_path = Some(folder);
                self.dirty = false;
                self.last_change = None;
                self.error = None;
                self.persist_session();
            }
            Err(message) => self.error = Some(message),
        }
    }

    fn persist_session(&self) {
        let session = SessionFile {
            title: self.title.clone(),
            artist: self.artist.clone(),
            bpm: (!self.bpm.trim().is_empty()).then(|| self.bpm.trim().to_string()),
            musical_key: (!self.musical_key.trim().is_empty())
                .then(|| self.musical_key.trim().to_string()),
            notes: self.notes_to_save(),
            first_beat: self.first_beat,
            offset_ms: self.offset_ms,
            audio_path: self
                .audio_path
                .as_ref()
                .map(|path| path.to_string_lossy().into_owned()),
            project_path: self
                .project_path
                .as_ref()
                .map(|path| path.to_string_lossy().into_owned()),
            playhead: self.playhead,
            lines: self.lines.clone(),
        };
        let _ = project::save_session(&session);
    }

    fn restore_session(&mut self) {
        let Some(session) = project::load_session() else {
            return;
        };
        self.title = session.title;
        self.artist = session.artist;
        self.bpm = session.bpm.unwrap_or_default();
        self.musical_key = session.musical_key.unwrap_or_default();
        self.notes = session.notes.unwrap_or_default();
        self.first_beat = session.first_beat;
        self.offset_ms = session.offset_ms;
        self.lines = session.lines;
        self.project_path = session
            .project_path
            .map(PathBuf::from)
            .filter(|path| path.is_dir());
        if let Some(path) = session
            .audio_path
            .map(PathBuf::from)
            .filter(|path| path.is_file())
        {
            self.begin_attach(path, false, Some(session.playhead));
        }
    }

    // MARK: - Timing

    fn seek(&mut self, seconds: f64) {
        let target = seconds.clamp(0.0, self.duration.max(0.0));
        self.playhead = target;
        if let Some(player) = &self.player {
            player.seek(target);
        }
    }

    fn toggle_play(&mut self) {
        {
            let Some(player) = &self.player else {
                self.error =
                    Some("Audio output is unavailable, so playback cannot start.".to_string());
                return;
            };
            if player.is_playing() {
                player.pause();
                self.was_playing = false;
                self.persist_session();
                return;
            }
        }
        if self.duration <= 0.0 {
            return;
        }
        if self.playhead >= self.duration - 0.05 {
            self.seek(0.0);
        }
        if let Some(player) = &self.player {
            player.seek(self.playhead);
            player.play();
        }
        self.was_playing = true;
    }

    fn advance_playback(&mut self) {
        let Some(player) = &self.player else { return };
        if player.take_failure() {
            self.error = Some(
                "Playback stopped: the temporary audio could not be read. Re-attach the beat to try again."
                    .to_string(),
            );
            // A read error is not the end of the track: keep the last position
            // and do not persist it as finished.
            self.was_playing = false;
            return;
        }
        if self.track.is_none() {
            return;
        }
        let position = player.position();
        if self.was_playing {
            if let (Some(start), Some(end)) = (self.loop_start, self.loop_end) {
                if end > start && position >= end - 0.02 {
                    player.seek(start);
                    player.play();
                    self.playhead = start;
                    self.was_playing = true;
                    return;
                }
            }
        }
        self.playhead = position.clamp(0.0, self.duration);
        let playing = player.is_playing();
        if self.was_playing && !playing {
            self.playhead = self.duration;
            self.persist_session();
        }
        self.was_playing = playing;
    }

    fn start_loop(&mut self, bars: u32) {
        let Some(beat) = self.beat_length() else {
            self.error = Some("Set a valid BPM before looping bars.".to_string());
            return;
        };
        let Some(origin) = self.first_beat else {
            self.error = Some("Set the first beat before looping bars.".to_string());
            return;
        };
        let bar = beat * 4.0;
        let start = origin + ((self.playhead - origin) / bar).floor().max(0.0) * bar;
        let end = start + bars as f64 * bar;
        if start >= self.duration || end > self.duration + 0.05 {
            self.error = Some("There is not enough audio remaining for this loop.".to_string());
            return;
        }
        self.loop_start = Some(start);
        self.loop_end = Some(end);
        self.seek(start);
    }

    fn tap_tempo(&mut self) {
        let now = Instant::now();
        if self
            .taps
            .last()
            .is_some_and(|last| now.duration_since(*last).as_secs_f64() > 3.0)
        {
            self.taps.clear();
        }
        self.taps.push(now);
        if self.taps.len() > 8 {
            self.taps.remove(0);
        }
        if self.taps.len() < 2 {
            return;
        }
        let interval = self
            .taps
            .last()
            .unwrap()
            .duration_since(self.taps[0])
            .as_secs_f64()
            / (self.taps.len() - 1) as f64;
        if interval <= 0.0 {
            return;
        }
        let bpm = 60.0 / interval;
        if (20.0..=400.0).contains(&bpm) {
            self.bpm = format!("{bpm:.1}");
            self.mark_dirty();
        }
    }

    fn analyze(&mut self) {
        let Some(track) = self.track.clone() else {
            return;
        };
        if self.analyzing {
            return;
        }
        self.analysis_token += 1;
        let token = self.analysis_token;
        self.analyzing = true;
        self.analysis = None;
        let (sender, receiver) = channel();
        self.analysis_rx = Some(receiver);
        std::thread::spawn(move || {
            let result = analysis::analyze(&track);
            let _ = sender.send((token, result));
        });
    }

    fn poll_analysis(&mut self) {
        let Some(receiver) = &self.analysis_rx else {
            return;
        };
        let received = match receiver.try_recv() {
            Ok(value) => Some(value),
            Err(TryRecvError::Empty) => None,
            Err(TryRecvError::Disconnected) => {
                self.analysis_rx = None;
                self.analyzing = false;
                return;
            }
        };
        let Some((token, result)) = received else {
            return;
        };
        self.analysis_rx = None;
        if token != self.analysis_token {
            return;
        }
        self.analyzing = false;
        if result.bpm.is_none() && result.key.is_none() {
            self.error = Some("Could not estimate tempo or key from this audio.".to_string());
        } else {
            self.analysis = Some(result);
        }
    }

    fn maybe_persist(&mut self) {
        if self
            .last_change
            .is_some_and(|changed| changed.elapsed() >= Duration::from_millis(700))
        {
            self.last_change = None;
            self.persist_session();
        }
    }

    // MARK: - Updates

    fn check_updates(&mut self) {
        if self.update_rx.is_some() {
            return;
        }
        self.update = None;
        let (sender, receiver) = channel();
        self.update_rx = Some(receiver);
        std::thread::spawn(move || {
            let _ = sender.send(update::check());
        });
    }

    fn poll_update(&mut self) {
        let Some(receiver) = &self.update_rx else {
            return;
        };
        let received = match receiver.try_recv() {
            Ok(value) => value,
            Err(TryRecvError::Empty) => return,
            Err(TryRecvError::Disconnected) => {
                self.update_rx = None;
                self.update = Some(Err("The update check stopped unexpectedly.".to_string()));
                return;
            }
        };
        self.update_rx = None;
        self.update = Some(received);
    }

    /// The version to offer in the header, when there is one.
    fn newer_release(&self) -> Option<String> {
        match &self.update {
            Some(Ok(Some(release))) => Some(release.version.clone()),
            _ => None,
        }
    }

    // MARK: - Frame

    fn handle_shortcuts(&mut self, ctx: &egui::Context) {
        // A dialog has the keyboard while it is open.
        if self.confirm.is_some()
            || self.show_guide
            || self.show_about
            || self.error.is_some()
            || self.editing_time.is_some()
        {
            return;
        }
        let typing = ctx.wants_keyboard_input();
        let (space, stamp, save, open, undo, left, right, guide) = ctx.input(|input| {
            // A plain key never fires with a modifier: Ctrl+S must save, not
            // stamp.
            let plain = input.modifiers.is_none();
            (
                !typing && plain && input.key_pressed(Key::Space),
                !typing && plain && input.key_pressed(Key::S),
                input.modifiers.command && input.key_pressed(Key::S),
                input.modifiers.command && input.key_pressed(Key::O),
                !typing && input.modifiers.command && input.key_pressed(Key::Z),
                !typing && plain && input.key_pressed(Key::ArrowLeft),
                !typing && plain && input.key_pressed(Key::ArrowRight),
                !typing && plain && input.key_pressed(Key::H),
            )
        });
        if space {
            self.toggle_play();
        }
        if stamp {
            self.stamp_next();
        }
        if save {
            self.save_project();
        }
        if open {
            self.request_open();
        }
        if undo {
            self.undo();
        }
        if left {
            self.seek(self.playhead - 5.0);
        }
        if right {
            self.seek(self.playhead + 5.0);
        }
        if guide {
            self.show_guide = true;
        }
    }

    fn handle_dropped_files(&mut self, ctx: &egui::Context) {
        let dropped = ctx.input(|input| input.raw.dropped_files.clone());
        for file in dropped {
            let Some(path) = file.path else { continue };
            let extension = path
                .extension()
                .and_then(|value| value.to_str())
                .unwrap_or_default()
                .to_lowercase();
            if extension == "lrc" || extension == "txt" {
                if self.lines.is_empty() {
                    self.import_lrc(&path);
                } else {
                    self.confirm = Some(Confirm::Import(path));
                }
            } else {
                self.begin_attach(path, true, None);
            }
        }
    }

    fn draw(&mut self, ctx: &egui::Context) {
        self.poll_load();
        self.poll_analysis();
        self.poll_update();
        self.advance_playback();
        self.maybe_persist();
        self.handle_shortcuts(ctx);
        self.handle_dropped_files(ctx);

        egui::TopBottomPanel::top("header")
            .frame(
                egui::Frame::default()
                    .fill(BG)
                    .inner_margin(Margin::symmetric(20, 14)),
            )
            .show(ctx, |ui| self.header(ui));

        egui::TopBottomPanel::bottom("transport")
            .frame(
                egui::Frame::default()
                    .fill(BG)
                    .inner_margin(Margin::symmetric(20, 10)),
            )
            .show(ctx, |ui| self.transport(ui));

        egui::SidePanel::left("tools")
            .exact_width(356.0)
            .resizable(false)
            .frame(
                egui::Frame::default()
                    .fill(BG)
                    .inner_margin(Margin::symmetric(20, 4)),
            )
            .show(ctx, |ui| self.sidebar(ui));

        egui::CentralPanel::default()
            .frame(egui::Frame::default().fill(BG).inner_margin(Margin {
                left: 0,
                right: 20,
                top: 4,
                bottom: 4,
            }))
            .show(ctx, |ui| self.sheet(ui));

        self.confirmation_window(ctx);
        self.error_window(ctx);
        self.about_window(ctx);
        self.guide_window(ctx);
        self.timestamp_window(ctx);

        let playing = self
            .player
            .as_ref()
            .is_some_and(|player| player.is_playing());
        if playing || self.last_change.is_some() || self.loading || self.analyzing {
            ctx.request_repaint_after(Duration::from_millis(33));
        }
    }

    // MARK: - Header

    fn header(&mut self, ui: &mut egui::Ui) {
        let newer = self.newer_release();
        ui.horizontal(|ui| {
            ui.vertical(|ui| {
                ui.label(RichText::new("Rustyics").size(26.0).strong());
                let saved = match &self.project_path {
                    Some(_) if self.dirty => "Unsaved changes",
                    Some(_) => "Saved",
                    None => "Session recovery only",
                };
                ui.label(
                    RichText::new(format!(
                        "{saved} · {} lines · {} timed",
                        self.lines.len(),
                        self.timed_count()
                    ))
                    .size(12.0)
                    .color(MUTED),
                );
            });
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if let Some(version) = &newer {
                    let chip = ui.add(
                        egui::Button::new(
                            RichText::new(format!("Update {version}"))
                                .size(11.5)
                                .color(Color32::from_rgb(8, 14, 26)),
                        )
                        .fill(ACCENT),
                    );
                    if chip.clicked() {
                        self.show_about = true;
                    }
                }
                if ui
                    .button(RichText::new(format!("v{}", update::CURRENT)).size(11.0))
                    .on_hover_text("About Rustyics and updates")
                    .clicked()
                {
                    self.show_about = true;
                }
                if ui.button("Guide").clicked() {
                    self.show_guide = true;
                }
                let attach = if self.audio_path.is_some() {
                    "Replace audio"
                } else {
                    "Attach audio"
                };
                if ui
                    .add(
                        egui::Button::new(
                            RichText::new(attach).color(Color32::from_rgb(8, 14, 26)),
                        )
                        .fill(ACCENT),
                    )
                    .clicked()
                {
                    self.choose_audio();
                }
                if ui.button("Save").clicked() {
                    self.save_project();
                }
                if ui.button("Open").clicked() {
                    self.request_open();
                }
            });
        });
    }

    // MARK: - Sidebar

    fn sidebar(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.selectable_value(&mut self.tab, 0, "Beat");
            ui.selectable_value(&mut self.tab, 1, "Timing");
        });
        ui.add_space(6.0);
        if self.tab == 0 {
            self.beat_tab(ui);
        } else {
            self.timing_tab(ui);
        }
    }

    fn beat_tab(&mut self, ui: &mut egui::Ui) {
        let audio_name = self
            .audio_path
            .as_ref()
            .and_then(|path| path.file_name())
            .map(|name| name.to_string_lossy().into_owned());
        let duration = self.duration;
        let has_audio = self.audio_path.is_some();
        let loading = self.loading;

        card(ui, |ui| {
            section(ui, "BEAT");
            ui.horizontal(|ui| {
                if loading {
                    ui.spinner();
                    ui.label(
                        RichText::new("Reading the waveform…")
                            .size(12.0)
                            .color(MUTED),
                    );
                } else if let Some(name) = &audio_name {
                    ui.label(RichText::new(name).size(13.0).strong());
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        ui.label(
                            RichText::new(lrc::format_time(duration, false))
                                .monospace()
                                .size(11.0)
                                .color(MUTED),
                        );
                    });
                } else {
                    ui.label(RichText::new("No audio attached").size(12.0).color(MUTED));
                }
            });
            self.waveform(ui);
            if !has_audio {
                ui.label(
                    RichText::new("Drop an MP3, WAV, FLAC, OGG or AAC file here, or attach one above. M4A is not supported on Windows yet.")
                        .size(11.5)
                        .color(MUTED),
                );
            }
        });

        card(ui, |ui| {
            section(ui, "SONG");
            let mut changed = false;
            changed |= field(ui, "Title", &mut self.title);
            changed |= field(ui, "Artist", &mut self.artist);
            ui.columns(2, |columns| {
                changed |= field(&mut columns[0], "BPM", &mut self.bpm);
                changed |= field(&mut columns[1], "Key", &mut self.musical_key);
            });
            ui.horizontal(|ui| {
                section(ui, "OFFSET");
                let mut offset = self.offset_ms;
                if ui
                    .add(egui::DragValue::new(&mut offset).speed(1.0).suffix(" ms"))
                    .changed()
                {
                    self.offset_ms = offset;
                    self.mark_dirty();
                }
            });
            if changed {
                self.mark_dirty();
            }
            if let Some(reference) = analysis::key_reference(&self.musical_key) {
                ui.label(RichText::new(reference).size(10.5).color(MUTED));
            }

            ui.add_space(2.0);
            ui.horizontal(|ui| {
                if ui.button("Tap tempo").clicked() {
                    self.tap_tempo();
                }
                if ui
                    .add_enabled(duration > 0.0, egui::Button::new("Set first beat"))
                    .clicked()
                {
                    self.first_beat = Some(self.playhead);
                    self.mark_dirty();
                }
                if let Some(first) = self.first_beat {
                    ui.label(
                        RichText::new(lrc::format_time(first, true))
                            .monospace()
                            .size(11.0)
                            .color(MUTED),
                    );
                }
            });
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(
                        self.track.is_some() && !self.analyzing,
                        egui::Button::new(if self.analyzing {
                            "Analyzing…"
                        } else {
                            "Suggest BPM & key"
                        }),
                    )
                    .clicked()
                {
                    self.analyze();
                }
                if self.first_beat.is_some() && ui.button("Clear first beat").clicked() {
                    self.first_beat = None;
                    self.mark_dirty();
                }
            });

            if let Some(result) = self.analysis.clone() {
                ui.horizontal_wrapped(|ui| {
                    if let Some(bpm) = result.bpm {
                        if ui.button(format!("Use {bpm:.1} BPM")).clicked() {
                            self.bpm = format!("{bpm:.1}");
                            self.mark_dirty();
                        }
                    }
                    if let Some(key) = &result.key {
                        if ui.button(format!("Use {key}")).clicked() {
                            self.musical_key = key.clone();
                            self.mark_dirty();
                        }
                    }
                });
                ui.label(
                    RichText::new("Estimates can be wrong; listen and check before applying.")
                        .size(10.0)
                        .color(MUTED),
                );
            }
        });
    }

    fn timing_tab(&mut self, ui: &mut egui::Ui) {
        let timed = self.timed_count();
        let untimed = self.untimed_written_count();
        let loop_label = match (self.loop_start, self.loop_end) {
            (Some(start), Some(end)) => format!(
                "Loop {} – {}",
                lrc::format_time(start, true),
                lrc::format_time(end, true)
            ),
            _ => "No loop".to_string(),
        };
        let beat = self.beat_length();
        let first_beat = self.first_beat;

        card(ui, |ui| {
            section(ui, "SHEET");
            ui.columns(3, |columns| {
                stat(&mut columns[0], "Lines", &self.lines.len().to_string());
                stat(&mut columns[1], "Timed", &timed.to_string());
                stat(&mut columns[2], "Untimed", &untimed.to_string());
            });
            ui.add_space(2.0);
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(!self.lines.is_empty(), egui::Button::new("Auto-time"))
                    .clicked()
                {
                    if timed > 0 {
                        self.confirm = Some(Confirm::AutoTime);
                    } else {
                        self.auto_time();
                    }
                }
                if ui
                    .add_enabled(timed > 0, egui::Button::new("Clear times"))
                    .clicked()
                {
                    self.confirm = Some(Confirm::ClearTimes);
                }
            });
            ui.label(
                RichText::new("Auto-time spreads written lines evenly from the start to the end of the track.")
                    .size(11.0)
                    .color(MUTED),
            );
        });

        card(ui, |ui| {
            section(ui, "BAR LOOP · 4/4");
            ui.label(RichText::new(&loop_label).size(12.5));
            ui.label(
                RichText::new(match (beat, first_beat) {
                    (Some(_), Some(_)) => "Use the Loop menu in the transport to loop 1, 2, 4 or 8 bars from the current bar.",
                    (Some(_), None) => "Set the first beat in the Beat tab to enable bar loops.",
                    _ => "Set a BPM and the first beat to enable bar loops.",
                })
                .size(11.0)
                .color(MUTED),
            );
            if self.loop_end.is_some() && ui.button("Clear loop").clicked() {
                self.loop_start = None;
                self.loop_end = None;
            }
        });

        card(ui, |ui| {
            section(ui, "PROJECT");
            if let Some(folder) = &self.project_path {
                ui.label(
                    RichText::new(
                        folder
                            .file_name()
                            .map(|name| name.to_string_lossy().into_owned())
                            .unwrap_or_else(|| folder.display().to_string()),
                    )
                    .size(12.5)
                    .strong(),
                );
                ui.label(
                    RichText::new(if self.dirty {
                        "Unsaved changes"
                    } else {
                        "Saved"
                    })
                    .size(11.0)
                    .color(MUTED),
                );
            } else {
                ui.label(RichText::new("Not saved as a project yet").size(12.5));
                ui.label(
                    RichText::new("The working sheet is recovered automatically after a restart.")
                        .size(11.0)
                        .color(MUTED),
                );
            }
            ui.label(
                RichText::new("BPM, key and the first beat are stored in project.json and do not change the .lrc.")
                    .size(10.5)
                    .color(MUTED),
            );
        });
    }

    fn waveform(&mut self, ui: &mut egui::Ui) {
        let (response, painter) = ui.allocate_painter(
            egui::vec2(ui.available_width(), 70.0),
            egui::Sense::click_and_drag(),
        );
        let rect = response.rect;
        painter.rect_filled(
            rect,
            egui::CornerRadius::same(10),
            Color32::from_rgba_unmultiplied(255, 255, 255, 7),
        );

        if self.duration > 0.0 && self.peaks.len() > 1 {
            let middle = rect.center().y;
            let played = self.playhead / self.duration;
            let played_x = rect.left() + rect.width() * played as f32;
            let step = rect.width() / (self.peaks.len() - 1) as f32;
            for (index, peak) in self.peaks.iter().enumerate() {
                let x = rect.left() + index as f32 * step;
                let height = peak.clamp(0.0, 1.0) * rect.height() * 0.44;
                let color = if x <= played_x {
                    ACCENT
                } else {
                    Color32::from_rgba_unmultiplied(255, 255, 255, 64)
                };
                painter.line_segment(
                    [
                        egui::pos2(x, middle - height),
                        egui::pos2(x, middle + height),
                    ],
                    Stroke::new(1.0_f32, color),
                );
            }
            if let (Some(beat), Some(origin)) = (self.beat_length(), self.first_beat) {
                let mut time = origin;
                let mut count = 0;
                while time <= self.duration && count < 10_000 {
                    let x = rect.left() + rect.width() * (time / self.duration) as f32;
                    let alpha = if count % 4 == 0 { 80 } else { 30 };
                    painter.line_segment(
                        [egui::pos2(x, rect.top()), egui::pos2(x, rect.bottom())],
                        Stroke::new(
                            1.0_f32,
                            Color32::from_rgba_unmultiplied(255, 255, 255, alpha),
                        ),
                    );
                    time += beat;
                    count += 1;
                }
            }
            if let (Some(start), Some(end)) = (self.loop_start, self.loop_end) {
                let left = rect.left() + rect.width() * (start / self.duration) as f32;
                let right = rect.left() + rect.width() * (end / self.duration) as f32;
                painter.rect_filled(
                    egui::Rect::from_min_max(
                        egui::pos2(left, rect.top()),
                        egui::pos2(right, rect.bottom()),
                    ),
                    egui::CornerRadius::same(6),
                    Color32::from_rgba_unmultiplied(140, 199, 255, 26),
                );
            }
            let x = rect.left() + rect.width() * played.clamp(0.0, 1.0) as f32;
            painter.line_segment(
                [egui::pos2(x, rect.top()), egui::pos2(x, rect.bottom())],
                Stroke::new(1.5_f32, Color32::WHITE),
            );
        } else {
            painter.text(
                rect.center(),
                Align2::CENTER_CENTER,
                if self.loading {
                    "Reading the waveform…"
                } else {
                    "Attach a beat to see its waveform"
                },
                FontId::proportional(12.0),
                MUTED,
            );
        }

        if (response.clicked() || response.dragged()) && self.duration > 0.0 {
            if let Some(pointer) = response.interact_pointer_pos() {
                let fraction = ((pointer.x - rect.left()) / rect.width()).clamp(0.0, 1.0);
                self.seek(fraction as f64 * self.duration);
            }
        }
    }

    // MARK: - Sheet

    fn sheet(&mut self, ui: &mut egui::Ui) {
        egui::Frame::default()
            .fill(CARD)
            .corner_radius(egui::CornerRadius::same(16))
            .stroke(Stroke::new(1.0_f32, EDGE))
            .inner_margin(Margin::same(16))
            .show(ui, |ui| {
                ui.set_min_size(egui::vec2(ui.available_width(), ui.available_height()));
                ui.horizontal(|ui| {
                    ui.vertical(|ui| {
                        section(ui, "LYRICS");
                        ui.label(
                            RichText::new(format!(
                                "{} lines · {} timed",
                                self.lines.len(),
                                self.timed_count()
                            ))
                            .size(11.0)
                            .color(MUTED),
                        );
                    });
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.button("Add line").clicked() {
                            self.add_line_after(None);
                        }
                        ui.toggle_value(&mut self.follow, "Follow");
                        if ui.button("Export .lrc").clicked() {
                            self.export_lrc();
                        }
                        if ui.button("Import .lrc").clicked() {
                            if let Some(path) = rfd::FileDialog::new()
                                .set_title("Import a .lrc lyric sheet")
                                .add_filter("LRC lyrics", &["lrc", "txt"])
                                .pick_file()
                            {
                                if self.lines.is_empty() {
                                    self.import_lrc(&path);
                                } else {
                                    self.confirm = Some(Confirm::Import(path));
                                }
                            }
                        }
                    });
                });
                ui.add_space(6.0);
                ui.separator();
                ui.add_space(4.0);

                if self.lines.is_empty() {
                    ui.vertical_centered(|ui| {
                        ui.add_space(80.0);
                        ui.label(RichText::new("Your lyric sheet is empty").size(22.0).strong());
                        ui.add_space(4.0);
                        ui.label(
                            RichText::new("Attach a beat, then write a line and press Return for the next one. Click a line's time to stamp it at the playhead, or let Auto-time spread the finished sheet across the track.")
                                .size(12.5)
                                .color(MUTED),
                        );
                        ui.add_space(10.0);
                        if ui
                            .add(
                                egui::Button::new(
                                    RichText::new("Write the first line")
                                        .color(Color32::from_rgb(8, 14, 26)),
                                )
                                .fill(ACCENT),
                            )
                            .clicked()
                        {
                            self.add_line_after(None);
                        }
                    });
                    return;
                }

                let playhead = self.playhead;
                let beat = self.beat_length();
                let has_audio = self.track.is_some();
                let current = self.current_line_index();
                let playing = self.player.as_ref().is_some_and(|player| player.is_playing());
                let follow = self.follow;
                let focus_id = self.focus_line.take();
                let mut action: Option<RowAction> = None;
                let mut changed = false;
                let mut add_row = false;

                egui::ScrollArea::vertical()
                    .auto_shrink([false, false])
                    .show(ui, |ui| {
                        for index in 0..self.lines.len() {
                            let line = &mut self.lines[index];
                            let is_current = current == Some(index);
                            let row = egui::Frame::default()
                                .fill(if is_current {
                                    Color32::from_rgba_unmultiplied(140, 199, 255, 28)
                                } else {
                                    Color32::from_rgba_unmultiplied(255, 255, 255, 6)
                                })
                                .corner_radius(egui::CornerRadius::same(10))
                                .inner_margin(Margin::symmetric(10, 7))
                                .show(ui, |ui| {
                                    ui.horizontal(|ui| {
                                        let label = line
                                            .start
                                            .map(|start| lrc::format_time(start, true))
                                            .unwrap_or_else(|| "—".to_string());
                                        let chip = ui.add_enabled(
                                            has_audio,
                                            egui::Button::new(
                                                RichText::new(label)
                                                    .monospace()
                                                    .size(11.0)
                                                    .color(if line.start.is_some() {
                                                        ACCENT
                                                    } else {
                                                        MUTED
                                                    }),
                                            )
                                            .min_size(egui::vec2(62.0, 26.0)),
                                        );
                                        if chip.clicked() {
                                            action = Some(match line.start {
                                                Some(start) => RowAction::Seek(start),
                                                None => RowAction::Stamp(index),
                                            });
                                        }

                                        let edit_id = egui::Id::new(("line", &line.id));
                                        if focus_id.as_deref() == Some(line.id.as_str()) {
                                            ui.memory_mut(|memory| memory.request_focus(edit_id));
                                        }
                                        let edit = ui.add(
                                            egui::TextEdit::singleline(&mut line.text)
                                                .id(edit_id)
                                                .hint_text("Write a line…")
                                                .font(FontId::proportional(16.0))
                                                .desired_width(f32::INFINITY),
                                        );
                                        if edit.changed() {
                                            changed = true;
                                        }
                                        if edit.lost_focus()
                                            && ui.input(|input| input.key_pressed(Key::Enter))
                                        {
                                            action = Some(RowAction::AddAfter(index));
                                        }

                                        ui.menu_button("⋯", |ui| {
                                            if ui.button("Set timestamp to playhead").clicked() {
                                                action = Some(RowAction::Stamp(index));
                                                ui.close_menu();
                                            }
                                            if let Some(start) = line.start {
                                                if ui.button("Earlier by 0.1 seconds").clicked() {
                                                    action = Some(RowAction::SetTime(
                                                        index,
                                                        (start - 0.1).max(0.0),
                                                    ));
                                                    ui.close_menu();
                                                }
                                                if ui.button("Later by 0.1 seconds").clicked() {
                                                    action = Some(RowAction::SetTime(index, start + 0.1));
                                                    ui.close_menu();
                                                }
                                                if let Some(beat) = beat {
                                                    if ui.button("Earlier by one beat").clicked() {
                                                        action = Some(RowAction::SetTime(
                                                            index,
                                                            (start - beat).max(0.0),
                                                        ));
                                                        ui.close_menu();
                                                    }
                                                    if ui.button("Later by one beat").clicked() {
                                                        action =
                                                            Some(RowAction::SetTime(index, start + beat));
                                                        ui.close_menu();
                                                    }
                                                }
                                            }
                                            if ui.button("Edit timestamp…").clicked() {
                                                action = Some(RowAction::EditTime(index));
                                                ui.close_menu();
                                            }
                                            ui.separator();
                                            if ui
                                                .add_enabled(
                                                    line.start.is_some(),
                                                    egui::Button::new("Clear timestamp"),
                                                )
                                                .clicked()
                                            {
                                                action = Some(RowAction::ClearTime(index));
                                                ui.close_menu();
                                            }
                                            if ui.button("Delete line").clicked() {
                                                action = Some(RowAction::Delete(index));
                                                ui.close_menu();
                                            }
                                        });
                                    });
                                });
                            if is_current && follow && playing {
                                ui.scroll_to_rect(row.response.rect, Some(Align::Center));
                            }
                            ui.add_space(4.0);
                        }
                        if ui
                            .add(
                                egui::Button::new(RichText::new("+ Add a line").color(MUTED))
                                    .frame(false),
                            )
                            .clicked()
                        {
                            add_row = true;
                        }
                    });

                if changed {
                    self.mark_dirty();
                }
                if add_row {
                    self.add_line_after(None);
                }
                match action {
                    Some(RowAction::Stamp(index)) => self.set_time(index, Some(playhead)),
                    Some(RowAction::Seek(time)) => self.seek(time),
                    Some(RowAction::SetTime(index, time)) => self.set_time(index, Some(time)),
                    Some(RowAction::ClearTime(index)) => self.set_time(index, None),
                    Some(RowAction::Delete(index)) => self.delete_line(index),
                    Some(RowAction::EditTime(index)) => {
                        if let Some(line) = self.lines.get(index) {
                            let value = line
                                .start
                                .map(|start| format!("{start:.2}"))
                                .unwrap_or_else(|| format!("{:.2}", self.playhead));
                            self.editing_time = Some((line.id.clone(), value));
                        }
                    }
                    Some(RowAction::AddAfter(index)) => self.add_line_after(Some(index)),
                    None => {}
                }
            });
    }

    // MARK: - Transport

    fn transport(&mut self, ui: &mut egui::Ui) {
        let duration = self.duration;
        let has_audio = self.track.is_some();
        let playing = self
            .player
            .as_ref()
            .is_some_and(|player| player.is_playing());
        let next_untimed = self.next_untimed_index();

        egui::Frame::default()
            .fill(CARD)
            .corner_radius(egui::CornerRadius::same(16))
            .stroke(Stroke::new(1.0_f32, EDGE))
            .inner_margin(Margin::symmetric(14, 10))
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    if ui
                        .add_enabled(has_audio, egui::Button::new("−10"))
                        .clicked()
                    {
                        self.seek(self.playhead - 10.0);
                    }
                    let play_text = if playing { "Pause" } else { "Play" };
                    if ui
                        .add_enabled(
                            has_audio,
                            egui::Button::new(
                                RichText::new(play_text)
                                    .strong()
                                    .color(Color32::from_rgb(8, 14, 26)),
                            )
                            .fill(ACCENT)
                            .min_size(egui::vec2(62.0, 30.0)),
                        )
                        .clicked()
                    {
                        self.toggle_play();
                    }
                    if ui
                        .add_enabled(has_audio, egui::Button::new("+10"))
                        .clicked()
                    {
                        self.seek(self.playhead + 10.0);
                    }

                    ui.label(
                        RichText::new(lrc::format_time(self.playhead, true))
                            .monospace()
                            .size(11.0)
                            .color(MUTED),
                    );
                    let mut position = self.playhead;
                    let slider = ui.add_enabled(
                        has_audio,
                        egui::Slider::new(&mut position, 0.0..=duration.max(0.01))
                            .show_value(false),
                    );
                    if slider.changed() {
                        self.seek(position);
                    }
                    ui.label(
                        RichText::new(lrc::format_time(duration, false))
                            .monospace()
                            .size(11.0)
                            .color(MUTED),
                    );

                    let loop_text = if self.loop_end.is_some() {
                        "Loop on"
                    } else {
                        "Loop"
                    };
                    ui.add_enabled_ui(has_audio, |ui| {
                        ui.menu_button(loop_text, |ui| {
                            if ui.button("Set loop start at playhead").clicked() {
                                self.loop_start = Some(self.playhead);
                                self.loop_end = None;
                                ui.close_menu();
                            }
                            if ui.button("Set loop end at playhead").clicked() {
                                if let Some(start) = self.loop_start {
                                    if self.playhead > start {
                                        self.loop_end = Some(self.playhead);
                                    } else {
                                        self.error = Some(
                                            "Set the start first, then choose an end after it."
                                                .to_string(),
                                        );
                                    }
                                } else {
                                    self.error = Some("Set the loop start first.".to_string());
                                }
                                ui.close_menu();
                            }
                            ui.separator();
                            let bars_ready =
                                self.beat_length().is_some() && self.first_beat.is_some();
                            for bars in [1u32, 2, 4, 8] {
                                let label = format!(
                                    "Loop {bars} bar{} from current bar (4/4)",
                                    if bars == 1 { "" } else { "s" }
                                );
                                if ui
                                    .add_enabled(bars_ready, egui::Button::new(label))
                                    .clicked()
                                {
                                    self.start_loop(bars);
                                    ui.close_menu();
                                }
                            }
                            if ui.button("Clear loop").clicked() {
                                self.loop_start = None;
                                self.loop_end = None;
                                ui.close_menu();
                            }
                        });
                    });

                    let target = next_untimed
                        .and_then(|index| self.lines.get(index))
                        .map(|line| {
                            let text = line.text.trim();
                            format!(
                                "{}. {}",
                                next_untimed.unwrap_or(0) + 1,
                                if text.is_empty() { "Empty line" } else { text }
                            )
                        })
                        .unwrap_or_else(|| {
                            if self.lines.is_empty() {
                                "No lines yet".to_string()
                            } else {
                                "All lines timed".to_string()
                            }
                        });
                    ui.vertical(|ui| {
                        ui.label(RichText::new("NEXT TO STAMP").size(9.0).color(MUTED));
                        ui.label(RichText::new(truncate(&target, 22)).size(11.0));
                    });
                    if ui
                        .add_enabled(
                            has_audio && next_untimed.is_some(),
                            egui::Button::new(RichText::new("Stamp").strong()),
                        )
                        .clicked()
                    {
                        self.stamp_next();
                    }
                });
            });
    }

    // MARK: - Dialogs

    fn confirmation_window(&mut self, ctx: &egui::Context) {
        let Some(confirm) = self.confirm.clone() else {
            return;
        };
        let (title, message, accept) = match &confirm {
            Confirm::AutoTime => (
                "Replace existing timestamps?",
                "Auto-time will spread every written line evenly across the track.",
                "Auto-time",
            ),
            Confirm::ClearTimes => (
                "Clear all timestamps?",
                "Every line keeps its text but loses its time.",
                "Clear timestamps",
            ),
            Confirm::Import(_) => (
                "Replace the current lyric sheet?",
                "Importing replaces the current lines and their timestamps.",
                "Choose file and import",
            ),
            Confirm::ExportUntimed => (
                "Some lines are untimed",
                "Written lines without a timestamp will not be exported.",
                "Export timed lines",
            ),
            Confirm::OpenAnother => (
                "Open another project?",
                "Unsaved project changes will be replaced. Save first to keep them.",
                "Choose project",
            ),
        };
        let mut accepted = false;
        let mut cancelled = false;
        egui::Window::new(title)
            .collapsible(false)
            .resizable(false)
            .anchor(Align2::CENTER_CENTER, egui::vec2(0.0, 0.0))
            .show(ctx, |ui| {
                ui.label(RichText::new(message).size(12.5).color(MUTED));
                ui.add_space(6.0);
                ui.horizontal(|ui| {
                    if ui.button(accept).clicked() {
                        accepted = true;
                    }
                    if ui.button("Cancel").clicked() {
                        cancelled = true;
                    }
                });
            });
        if accepted {
            self.confirm = None;
            match confirm {
                Confirm::AutoTime => self.auto_time(),
                Confirm::ClearTimes => self.clear_times(),
                Confirm::Import(path) => self.import_lrc(&path),
                Confirm::ExportUntimed => self.write_lrc(),
                Confirm::OpenAnother => self.choose_project(),
            }
        } else if cancelled {
            self.confirm = None;
        }
    }

    fn error_window(&mut self, ctx: &egui::Context) {
        let Some(message) = self.error.clone() else {
            return;
        };
        let mut dismiss = false;
        egui::Window::new("Rustyics")
            .collapsible(false)
            .resizable(false)
            .anchor(Align2::CENTER_CENTER, egui::vec2(0.0, 0.0))
            .show(ctx, |ui| {
                ui.label(RichText::new(message).size(12.5));
                ui.add_space(6.0);
                if ui.button("OK").clicked() {
                    dismiss = true;
                }
            });
        if dismiss {
            self.error = None;
        }
    }

    fn about_window(&mut self, ctx: &egui::Context) {
        if !self.show_about {
            return;
        }
        let mut open = true;
        let state = self.update.clone();
        let mut recheck = false;
        let mut close = false;
        egui::Window::new("About Rustyics")
            .open(&mut open)
            .collapsible(false)
            .resizable(false)
            .default_width(430.0)
            .show(ctx, |ui| {
                ui.label(RichText::new("Rustyics").size(22.0).strong());
                ui.label(
                    RichText::new(format!(
                        "Version {} · Windows x64 · the sheet, the beat and the .lrc",
                        update::CURRENT
                    ))
                    .size(11.5)
                    .color(MUTED),
                );
                ui.add_space(10.0);
                match state {
                    None => {
                        ui.horizontal(|ui| {
                            ui.spinner();
                            ui.label(
                                RichText::new("Asking GitHub for the newest release…")
                                    .size(12.0)
                                    .color(MUTED),
                            );
                        });
                    }
                    Some(Ok(None)) => {
                        ui.label(
                            RichText::new("This is the newest version.")
                                .size(13.0)
                                .strong(),
                        );
                        ui.label(
                            RichText::new(
                                "A newer build will be offered here as soon as it is published.",
                            )
                            .size(11.5)
                            .color(MUTED),
                        );
                    }
                    Some(Ok(Some(release))) => {
                        ui.label(
                            RichText::new(format!("Rustyics {} is available.", release.version))
                                .size(14.0)
                                .strong(),
                        );
                        ui.label(
                            RichText::new(if release.installer {
                                "Run the download: it closes Rustyics, installs the new build in the same place and leaves your projects and the recovered session alone."
                            } else {
                                "Unzip the download over the folder this copy lives in; replacing Rustyics.exe is the whole update. Your projects and the recovered session are kept."
                            })
                            .size(11.5)
                            .color(MUTED),
                        );
                        ui.add_space(6.0);
                        ui.horizontal(|ui| {
                            if ui
                                .add(
                                    egui::Button::new(
                                        RichText::new("Download the update")
                                            .strong()
                                            .color(Color32::from_rgb(8, 14, 26)),
                                    )
                                    .fill(ACCENT),
                                )
                                .clicked()
                            {
                                update::open_in_browser(&release.download);
                            }
                            if ui.button("Release page").clicked() {
                                update::open_in_browser(&release.page);
                            }
                        });
                    }
                    Some(Err(message)) => {
                        ui.label(
                            RichText::new("The update check could not finish.")
                                .size(13.0)
                                .strong(),
                        );
                        ui.label(RichText::new(message).size(11.5).color(MUTED));
                    }
                }
                ui.add_space(10.0);
                ui.horizontal(|ui| {
                    let checking = self.update_rx.is_some();
                    if ui
                        .add_enabled(
                            !checking,
                            egui::Button::new(if checking {
                                "Checking…"
                            } else {
                                "Check for updates"
                            }),
                        )
                        .clicked()
                    {
                        recheck = true;
                    }
                    if ui.button("All releases").clicked() {
                        update::open_in_browser(update::RELEASES);
                    }
                    if ui.button("Close").clicked() {
                        close = true;
                    }
                });
            });
        if recheck {
            self.check_updates();
        }
        self.show_about = open && !close;
    }

    fn guide_window(&mut self, ctx: &egui::Context) {
        let mut open = self.show_guide;
        let mut close = false;
        egui::Window::new("Rustyics guide · Windows")
            .open(&mut open)
            .resizable(false)
            .default_width(500.0)
            .show(ctx, |ui| {
                ui.label(RichText::new("Timing a sheet").size(15.0).strong());
                ui.label(
                    RichText::new("Attach a beat, press Play (Space), and click a line's time chip or press Stamp (S) to give that moment to the next untimed line. A timed chip jumps back to its lyric.")
                        .size(12.0)
                        .color(MUTED),
                );
                ui.add_space(8.0);
                ui.label(RichText::new("Helpful keys").size(15.0).strong());
                for (keys, action) in [
                    ("Space", "Play or pause"),
                    ("S", "Stamp the next untimed line"),
                    ("← / →", "Back or forward 5 seconds"),
                    ("Ctrl+S", "Save the project"),
                    ("Ctrl+O", "Open a project folder"),
                    ("Ctrl+Z", "Undo the last line or timing change"),
                    ("H", "Open this guide"),
                ] {
                    ui.horizontal(|ui| {
                        ui.label(RichText::new(keys).monospace().size(11.5).color(ACCENT));
                        ui.label(RichText::new(action).size(11.5).color(MUTED));
                    });
                }
                ui.add_space(8.0);
                ui.label(RichText::new("BPM, key and bar loops").size(15.0).strong());
                ui.label(
                    RichText::new("BPM and key are optional notes saved in the project. Tap tempo averages your clicks; Set first beat marks the downbeat at the playhead. With both set, the waveform shows a beat grid and the Loop menu can loop 1, 2, 4 or 8 bars in 4/4.")
                        .size(12.0)
                        .color(MUTED),
                );
                ui.add_space(8.0);
                ui.label(RichText::new("Files").size(15.0).strong());
                ui.label(
                    RichText::new("A .rustyics project is a folder holding project.json, lyrics.lrc and a copy of the beat. The working sheet is also kept in %APPDATA%\\Rustyics\\session.json, so quitting without saving does not lose it. Supported audio: MP3, WAV, FLAC, OGG and AAC; M4A is not supported in this version.")
                        .size(12.0)
                        .color(MUTED),
                );
                ui.add_space(8.0);
                ui.label(RichText::new("Updating").size(15.0).strong());
                ui.label(
                    RichText::new(format!("The version button in the header opens About, which checks GitHub for a newer build and links to its download. This copy is version {}.", update::CURRENT))
                        .size(12.0)
                        .color(MUTED),
                );
                ui.add_space(10.0);
                if ui.button("Close").clicked() {
                    close = true;
                }
            });
        self.show_guide = open && !close;
    }

    fn timestamp_window(&mut self, ctx: &egui::Context) {
        let Some((_id, text)) = &mut self.editing_time else {
            return;
        };
        let mut apply = false;
        let mut cancel = false;
        egui::Window::new("Timestamp in seconds")
            .collapsible(false)
            .resizable(false)
            .anchor(Align2::CENTER_CENTER, egui::vec2(0.0, 0.0))
            .show(ctx, |ui| {
                ui.label(
                    RichText::new("Seconds from the start of the track.")
                        .size(11.5)
                        .color(MUTED),
                );
                ui.add(egui::TextEdit::singleline(text).desired_width(160.0));
                ui.horizontal(|ui| {
                    if ui.button("Set").clicked() {
                        apply = true;
                    }
                    if ui.button("Cancel").clicked() {
                        cancel = true;
                    }
                });
            });
        if apply {
            let Some((id, text)) = self.editing_time.take() else {
                return;
            };
            match text.trim().parse::<f64>() {
                Ok(seconds) if seconds.is_finite() && seconds >= 0.0 => {
                    if let Some(index) = self.lines.iter().position(|line| line.id == id) {
                        self.set_time(index, Some(seconds));
                    }
                }
                _ => {
                    self.error = Some("Enter a valid, nonnegative number of seconds.".to_string());
                }
            }
        } else if cancel {
            self.editing_time = None;
        }
    }
}

impl eframe::App for App {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.draw(ctx);
    }
}

fn configure(ctx: &egui::Context) {
    let mut visuals = egui::Visuals::dark();
    visuals.panel_fill = BG;
    visuals.window_fill = Color32::from_rgb(16, 19, 33);
    visuals.extreme_bg_color = Color32::from_rgb(8, 10, 18);
    visuals.faint_bg_color = Color32::from_rgb(18, 22, 37);
    visuals.override_text_color = Some(Color32::from_rgb(234, 238, 248));
    visuals.hyperlink_color = ACCENT;
    visuals.selection.bg_fill = Color32::from_rgba_unmultiplied(140, 199, 255, 70);
    visuals.widgets.inactive.bg_fill = Color32::from_rgba_unmultiplied(255, 255, 255, 12);
    visuals.widgets.inactive.weak_bg_fill = Color32::from_rgba_unmultiplied(255, 255, 255, 10);
    visuals.widgets.hovered.bg_fill = Color32::from_rgba_unmultiplied(255, 255, 255, 24);
    visuals.widgets.hovered.weak_bg_fill = Color32::from_rgba_unmultiplied(255, 255, 255, 20);
    visuals.widgets.active.bg_fill = Color32::from_rgba_unmultiplied(140, 199, 255, 60);
    visuals.widgets.active.weak_bg_fill = Color32::from_rgba_unmultiplied(140, 199, 255, 50);
    visuals.widgets.noninteractive.bg_fill = CARD;
    ctx.set_visuals(visuals);

    let mut style = (*ctx.style()).clone();
    style.spacing.item_spacing = egui::vec2(8.0, 6.0);
    style.spacing.button_padding = egui::vec2(9.0, 5.0);
    style.spacing.interact_size = egui::vec2(30.0, 24.0);
    style.text_styles = [
        (
            TextStyle::Heading,
            FontId::new(24.0, FontFamily::Proportional),
        ),
        (TextStyle::Body, FontId::new(13.5, FontFamily::Proportional)),
        (
            TextStyle::Button,
            FontId::new(12.5, FontFamily::Proportional),
        ),
        (
            TextStyle::Small,
            FontId::new(11.0, FontFamily::Proportional),
        ),
        (
            TextStyle::Monospace,
            FontId::new(11.5, FontFamily::Monospace),
        ),
    ]
    .into();
    ctx.set_style(style);
}

fn card<R>(ui: &mut egui::Ui, add: impl FnOnce(&mut egui::Ui) -> R) -> R {
    egui::Frame::default()
        .fill(CARD)
        .corner_radius(egui::CornerRadius::same(14))
        .stroke(Stroke::new(1.0_f32, EDGE))
        .inner_margin(Margin::same(14))
        .show(ui, add)
        .inner
}

fn section(ui: &mut egui::Ui, text: &str) {
    ui.label(RichText::new(text).size(10.0).strong().color(MUTED));
}

fn field(ui: &mut egui::Ui, label: &str, value: &mut String) -> bool {
    section(ui, &label.to_uppercase());
    ui.add(
        egui::TextEdit::singleline(value)
            .desired_width(f32::INFINITY)
            .margin(egui::vec2(5.0, 4.0)),
    )
    .changed()
}

fn stat(ui: &mut egui::Ui, label: &str, value: &str) {
    ui.vertical(|ui| {
        ui.label(RichText::new(value).size(18.0).strong());
        section(ui, label);
    });
}

fn truncate(text: &str, limit: usize) -> String {
    if text.chars().count() <= limit {
        text.to_string()
    } else {
        let mut out: String = text.chars().take(limit.saturating_sub(1)).collect();
        out.push('…');
        out
    }
}

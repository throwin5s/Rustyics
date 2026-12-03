//! Decoding and playback for the Windows app.
//!
//! A track is decoded once to a temporary 16-bit PCM file. Playback reads a
//! bounded window from that file into the output callback, and the analyzer
//! reads spans from it, so memory stays flat however long the track is. The
//! file is removed when the track is dropped.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, Sample, SampleFormat, SizedSample, StreamConfig};
use std::fs::{self, File, OpenOptions};
use std::io::{BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::DecoderOptions;
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

const PEAK_COUNT: usize = 720;
/// Seconds of audio kept in memory for playback.
const WINDOW_SECONDS: usize = 20;
/// Seconds of runway left before the next window is read.
const PREFETCH_SECONDS: usize = 4;
const SAMPLE_SCALE: f32 = 1.0 / 32768.0;
/// What the seek slot holds when no seek is waiting.
const NO_SEEK: u64 = u64::MAX;

pub struct Track {
    store: PcmStore,
    pub sample_rate: u32,
    pub frames: usize,
    pub duration: f64,
}

impl Track {
    /// Interleaved left/right frames, converted back to floats for playback.
    pub fn stereo(&self, start: usize, frames: usize) -> Result<Vec<f32>, String> {
        let pcm = self.store.read(start, frames, self.frames)?;
        Ok(pcm
            .into_iter()
            .map(|sample| sample as f32 * SAMPLE_SCALE)
            .collect())
    }

    /// A downmix of `frames` frames starting at `start`.
    pub fn mono(&self, start: usize, frames: usize) -> Vec<f32> {
        match self.store.read(start, frames, self.frames) {
            Ok(pcm) => pcm
                .chunks_exact(2)
                .map(|pair| (pair[0] as f32 + pair[1] as f32) * 0.5 * SAMPLE_SCALE)
                .collect(),
            Err(_) => Vec::new(),
        }
    }
}

struct PcmStore {
    path: PathBuf,
}

impl PcmStore {
    /// Interleaved stereo samples for `frames` frames starting at `start`.
    fn read(&self, start: usize, frames: usize, total: usize) -> Result<Vec<i16>, String> {
        let start = start.min(total);
        let frames = frames.min(total - start);
        if frames == 0 {
            return Ok(Vec::new());
        }
        let mut file = File::open(&self.path)
            .map_err(|error| format!("Could not read the temporary audio: {error}"))?;
        file.seek(SeekFrom::Start((start * 4) as u64))
            .map_err(|error| format!("Could not read the temporary audio: {error}"))?;
        let mut bytes = vec![0u8; frames * 4];
        file.read_exact(&mut bytes)
            .map_err(|error| format!("Could not read the temporary audio: {error}"))?;
        Ok(bytes
            .chunks_exact(2)
            .map(|pair| i16::from_le_bytes([pair[0], pair[1]]))
            .collect())
    }
}

impl Drop for PcmStore {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

pub struct Loaded {
    pub track: Arc<Track>,
    pub peaks: Vec<f32>,
    /// Set when damaged or unreadable frames were skipped: the track still
    /// plays, but it may be shorter than the file.
    pub warning: Option<String>,
}

/// The temporary file, removed unless it is handed to a `PcmStore`.
struct TempFile {
    path: PathBuf,
    keep: bool,
}

impl TempFile {
    fn new(path: PathBuf) -> Self {
        Self { path, keep: false }
    }

    fn keep(&mut self) {
        self.keep = true;
    }
}

impl Drop for TempFile {
    fn drop(&mut self) {
        if !self.keep {
            let _ = fs::remove_file(&self.path);
        }
    }
}

pub fn decode(path: &Path) -> Result<Loaded, String> {
    let file =
        File::open(path).map_err(|error| format!("Could not open {}: {error}", path.display()))?;
    let source = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(extension) = path.extension().and_then(|value| value.to_str()) {
        hint.with_extension(extension);
    }
    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            source,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|error| format!("{} is not audio Rustyics can read: {error}", path.display()))?;
    let mut format = probed.format;
    let track = format
        .default_track()
        .ok_or_else(|| "This file has no audio track in it.".to_string())?;
    let track_id = track.id;
    let params = track.codec_params.clone();
    let sample_rate = params
        .sample_rate
        .filter(|rate| *rate > 0)
        .ok_or_else(|| "This audio has no valid sample rate.".to_string())?;
    let mut decoder = symphonia::default::get_codecs()
        .make(&params, &DecoderOptions::default())
        .map_err(|error| format!("This audio uses a codec Rustyics cannot decode: {error}"))?;

    let temp = temp_path();
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)
        .map_err(|error| format!("Could not make a temporary audio file: {error}"))?;
    // Arm the cleanup only after the file exists, so a failed create cannot
    // remove a file this process did not make.
    let mut guard = TempFile::new(temp.clone());
    let mut writer = BufWriter::with_capacity(1 << 20, file);

    // One waveform peak every fortieth of a second; the 720 buckets are filled
    // from these after the decode, so the whole track never has to be in memory.
    let section_frames = (sample_rate as usize / 25).max(1);
    let mut sections: Vec<f32> = Vec::new();
    let mut section_max = 0.0f32;
    let mut section_count = 0usize;
    let mut frames_total = 0usize;
    let mut bytes: Vec<u8> = Vec::new();
    let mut damaged = 0usize;
    let mut reset = false;

    loop {
        let packet = match format.next_packet() {
            Ok(packet) => packet,
            Err(SymphoniaError::IoError(error))
                if error.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break
            }
            Err(SymphoniaError::ResetRequired) => {
                reset = true;
                break;
            }
            Err(error) => return Err(format!("Could not read {}: {error}", path.display())),
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(decoded) => decoded,
            Err(SymphoniaError::DecodeError(_)) => {
                damaged += 1;
                continue;
            }
            Err(SymphoniaError::IoError(error))
                if error.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break
            }
            Err(error) => return Err(format!("Could not decode {}: {error}", path.display())),
        };
        let spec = *decoded.spec();
        let channels = spec.channels.count().max(1);
        let frames = decoded.frames();
        let mut buffer = SampleBuffer::<f32>::new(frames as u64, spec);
        buffer.copy_interleaved_ref(decoded);
        let data = buffer.samples();
        bytes.clear();
        bytes.reserve(frames * 4);
        for frame in 0..frames {
            let base = frame * channels;
            let left = data.get(base).copied().unwrap_or(0.0);
            let right = if channels > 1 {
                data.get(base + 1).copied().unwrap_or(left)
            } else {
                left
            };
            section_max = section_max.max(left.abs()).max(right.abs());
            section_count += 1;
            if section_count == section_frames {
                sections.push(section_max);
                section_max = 0.0;
                section_count = 0;
            }
            bytes.extend_from_slice(&to_pcm(left).to_le_bytes());
            bytes.extend_from_slice(&to_pcm(right).to_le_bytes());
        }
        writer.write_all(&bytes).map_err(|error| {
            format!("Could not store the decoded audio: {error}. The temporary folder may be full.")
        })?;
        frames_total += frames;
    }

    if frames_total == 0 {
        return Err(format!("{} has no playable audio in it.", path.display()));
    }
    if section_count > 0 {
        sections.push(section_max);
    }
    writer
        .flush()
        .map_err(|error| format!("Could not store the decoded audio: {error}"))?;
    drop(writer);
    guard.keep();

    let peaks = peaks_from_sections(&sections);
    let track = Arc::new(Track {
        store: PcmStore { path: temp },
        sample_rate,
        frames: frames_total,
        duration: frames_total as f64 / sample_rate as f64,
    });
    let warning = if reset {
        Some(
            "This file changes format part-way through, so the rest of it was skipped.".to_string(),
        )
    } else if damaged > 0 {
        Some(format!(
            "{damaged} damaged audio frame(s) were skipped; the track may be shorter than the file."
        ))
    } else {
        None
    };
    Ok(Loaded {
        track,
        peaks,
        warning,
    })
}

fn temp_path() -> PathBuf {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|time| time.as_nanos())
        .unwrap_or(0);
    std::env::temp_dir().join(format!(
        "rustyics-{}-{nanos}-{}.pcm",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ))
}

fn to_pcm(value: f32) -> i16 {
    (value.clamp(-1.0, 1.0) * i16::MAX as f32).round() as i16
}

/// The 720 waveform buckets, scaled so the loudest one is full height.
fn peaks_from_sections(sections: &[f32]) -> Vec<f32> {
    let mut peaks = vec![0.0f32; PEAK_COUNT];
    if sections.is_empty() {
        return peaks;
    }
    for (index, peak) in sections.iter().enumerate() {
        let first = index * PEAK_COUNT / sections.len();
        let last = ((index + 1) * PEAK_COUNT / sections.len())
            .max(first + 1)
            .min(PEAK_COUNT);
        for slot in &mut peaks[first..last] {
            *slot = slot.max(*peak);
        }
    }
    let loudest = peaks.iter().copied().fold(0.0f32, f32::max);
    if loudest > 0.0 {
        for peak in &mut peaks {
            *peak = (*peak / loudest).clamp(0.0, 1.0);
        }
    }
    peaks
}

#[derive(Default)]
struct Window {
    start: usize,
    samples: Vec<f32>,
}

impl Window {
    /// Frames held in the window.
    fn len(&self) -> usize {
        self.samples.len() / 2
    }
}

struct Shared {
    window: Mutex<Window>,
    pos: AtomicU64,
    playing: AtomicBool,
    rate: AtomicU64,
    total: AtomicU64,
    /// The next position to apply, as `f64` bits; `NO_SEEK` when idle.
    seek: AtomicU64,
    /// Set when playback had to stop because the temporary file is unreadable.
    failed: AtomicBool,
}

/// Clears playback for a new track, or for none. Taking the window lock means
/// an in-flight callback finishes its buffer first, so the reset can never be
/// overwritten by a playhead write from the old track.
fn reset(shared: &Shared, rate: u64, total: u64) {
    if let Ok(mut window) = shared.window.lock() {
        let old = std::mem::take(&mut *window);
        shared.rate.store(rate, Ordering::Relaxed);
        shared.total.store(total, Ordering::Relaxed);
        shared.pos.store(0f64.to_bits(), Ordering::Relaxed);
        shared.seek.store(NO_SEEK, Ordering::Relaxed);
        shared.playing.store(false, Ordering::Relaxed);
        shared.failed.store(false, Ordering::Relaxed);
        drop(window);
        drop(old);
    }
}

pub struct Player {
    _stream: cpal::Stream,
    shared: Arc<Shared>,
    stop: Arc<AtomicBool>,
    feeder: Option<std::thread::JoinHandle<()>>,
    track: Option<Arc<Track>>,
}

impl Player {
    pub fn new() -> Result<Self, String> {
        let host = cpal::default_host();
        let device = host
            .default_output_device()
            .ok_or_else(|| "No audio output device was found.".to_string())?;
        let supported = device
            .default_output_config()
            .map_err(|error| format!("Could not read the audio output format: {error}"))?;
        let sample_format = supported.sample_format();
        let config: StreamConfig = supported.config();
        let shared = Arc::new(Shared {
            window: Mutex::new(Window::default()),
            pos: AtomicU64::new(0f64.to_bits()),
            playing: AtomicBool::new(false),
            rate: AtomicU64::new(0),
            total: AtomicU64::new(0),
            seek: AtomicU64::new(NO_SEEK),
            failed: AtomicBool::new(false),
        });
        let stream = match sample_format {
            SampleFormat::F32 => build::<f32>(&device, &config, shared.clone())
                .map_err(|error| format!("Could not open audio playback: {error}")),
            SampleFormat::I16 => build::<i16>(&device, &config, shared.clone())
                .map_err(|error| format!("Could not open audio playback: {error}")),
            SampleFormat::U16 => build::<u16>(&device, &config, shared.clone())
                .map_err(|error| format!("Could not open audio playback: {error}")),
            other => Err(format!(
                "This computer's audio format ({other:?}) is not supported."
            )),
        }?;
        stream
            .play()
            .map_err(|error| format!("Could not start audio playback: {error}"))?;
        Ok(Self {
            _stream: stream,
            shared,
            stop: Arc::new(AtomicBool::new(false)),
            feeder: None,
            track: None,
        })
    }

    pub fn load(&mut self, track: Arc<Track>) {
        self.stop_feeder();
        reset(&self.shared, track.sample_rate as u64, track.frames as u64);
        self.track = Some(track);
        self.start_feeder();
    }

    pub fn unload(&mut self) {
        self.stop_feeder();
        self.track = None;
        reset(&self.shared, 0, 0);
    }

    pub fn play(&self) {
        self.shared.playing.store(true, Ordering::Relaxed);
    }

    pub fn pause(&self) {
        self.shared.playing.store(false, Ordering::Relaxed);
    }

    pub fn is_playing(&self) -> bool {
        self.shared.playing.load(Ordering::Relaxed)
    }

    /// Reports once that playback stopped because the audio file disappeared.
    pub fn take_failure(&self) -> bool {
        self.shared.failed.swap(false, Ordering::Relaxed)
    }

    pub fn position(&self) -> f64 {
        let rate = self.shared.rate.load(Ordering::Relaxed).max(1);
        let seek = self.shared.seek.load(Ordering::Relaxed);
        let frames = if seek != NO_SEEK {
            f64::from_bits(seek)
        } else {
            f64::from_bits(self.shared.pos.load(Ordering::Relaxed))
        };
        frames / rate as f64
    }

    pub fn seek(&self, seconds: f64) {
        let rate = self.shared.rate.load(Ordering::Relaxed) as f64;
        if rate <= 0.0 {
            return;
        }
        let total = self.shared.total.load(Ordering::Relaxed) as f64;
        let target = (seconds.max(0.0) * rate).clamp(0.0, total);
        self.shared.pos.store(target.to_bits(), Ordering::Relaxed);
        self.shared.seek.store(target.to_bits(), Ordering::Relaxed);
    }

    fn start_feeder(&mut self) {
        let Some(track) = self.track.clone() else {
            return;
        };
        self.stop.store(false, Ordering::Relaxed);
        let stop = Arc::clone(&self.stop);
        let shared = Arc::clone(&self.shared);
        self.feeder = Some(std::thread::spawn(move || feed(shared, track, stop)));
    }

    fn stop_feeder(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(handle) = self.feeder.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        self.stop_feeder();
    }
}

/// Keeps a window of audio loaded around the playhead.
fn feed(shared: Arc<Shared>, track: Arc<Track>, stop: Arc<AtomicBool>) {
    let window_frames = WINDOW_SECONDS * track.sample_rate as usize;
    let margin = PREFETCH_SECONDS * track.sample_rate as usize;
    while !stop.load(Ordering::Relaxed) {
        let pos = f64::from_bits(shared.pos.load(Ordering::Relaxed));
        let start = (pos.max(0.0) as usize).min(track.frames);
        let covered = shared.window.lock().is_ok_and(|window| {
            let end = window.start + window.len();
            pos >= window.start as f64
                && pos < end as f64
                && (end >= track.frames || start + margin < end)
        });
        if covered || start >= track.frames {
            std::thread::sleep(Duration::from_millis(20));
            continue;
        }
        match track.stereo(start, window_frames) {
            Ok(samples) if !samples.is_empty() => {
                let end = start + samples.len() / 2;
                let now = f64::from_bits(shared.pos.load(Ordering::Relaxed));
                if now < start as f64 || now >= end as f64 {
                    continue;
                }
                if let Ok(mut window) = shared.window.lock() {
                    window.start = start;
                    let old = std::mem::replace(&mut window.samples, samples);
                    drop(window);
                    drop(old);
                }
            }
            Ok(_) => std::thread::sleep(Duration::from_millis(50)),
            Err(error) => {
                // A read error means the temp file is gone; retrying would keep
                // reopening the error, so stop this feeder and drop the stale
                // window instead of letting it replay old audio.
                eprintln!("Rustyics audio: {error}");
                shared.playing.store(false, Ordering::Relaxed);
                shared.failed.store(true, Ordering::Relaxed);
                if let Ok(mut window) = shared.window.lock() {
                    let old = std::mem::take(&mut *window);
                    drop(window);
                    drop(old);
                }
                break;
            }
        }
    }
}

fn build<T>(
    device: &cpal::Device,
    config: &StreamConfig,
    shared: Arc<Shared>,
) -> Result<cpal::Stream, cpal::BuildStreamError>
where
    T: SizedSample + FromSample<f32>,
{
    let channels = config.channels as usize;
    let rate = config.sample_rate.0 as f64;
    device.build_output_stream(
        config,
        move |data: &mut [T], _| fill(data, channels, rate, &shared),
        |error| eprintln!("Rustyics audio: {error}"),
        None,
    )
}

fn fill<T>(data: &mut [T], channels: usize, device_rate: f64, shared: &Shared)
where
    T: SizedSample + FromSample<f32>,
{
    let channels = channels.max(1);

    // Hold the window for the whole callback: a reset waits for this buffer, so
    // the playhead written below can never belong to a replaced track.
    let Ok(window) = shared.window.lock() else {
        silence(data);
        return;
    };

    // A seek is a request this callback applies itself, so it cannot be lost to
    // the position write at the end of a buffer.
    let request = shared.seek.swap(NO_SEEK, Ordering::Relaxed);
    let mut pos = f64::from_bits(if request == NO_SEEK {
        shared.pos.load(Ordering::Relaxed)
    } else {
        request
    });

    if !shared.playing.load(Ordering::Relaxed) {
        shared.pos.store(pos.to_bits(), Ordering::Relaxed);
        silence(data);
        return;
    }

    let total = shared.total.load(Ordering::Relaxed) as f64;
    let rate = shared.rate.load(Ordering::Relaxed) as f64;
    if total <= 0.0 || rate <= 0.0 {
        silence(data);
        return;
    }
    if pos >= total {
        shared.playing.store(false, Ordering::Relaxed);
        shared.pos.store(total.to_bits(), Ordering::Relaxed);
        silence(data);
        return;
    }

    let start = window.start as f64;
    let end = (window.start + window.len()) as f64;
    if pos < start || pos >= end {
        // The feeder has not caught up with the seek yet.
        shared.pos.store(pos.to_bits(), Ordering::Relaxed);
        silence(data);
        return;
    }

    let step = rate / device_rate;
    let mut starving = false;
    for frame in data.chunks_mut(channels) {
        if starving || pos >= total || pos >= end {
            starving = true;
            silence(frame);
            continue;
        }
        let index = pos as usize;
        let local = index - window.start;
        let next = (local + 1).min(window.len() - 1);
        let fraction = pos - index as f64;
        let left = window.samples[local * 2] as f64 * (1.0 - fraction)
            + window.samples[next * 2] as f64 * fraction;
        let right = window.samples[local * 2 + 1] as f64 * (1.0 - fraction)
            + window.samples[next * 2 + 1] as f64 * fraction;
        let (left, right) = (left as f32, right as f32);
        if channels <= 1 {
            frame[0] = T::from_sample((left + right) * 0.5);
        } else {
            frame[0] = T::from_sample(left);
            frame[1] = T::from_sample(right);
            silence(&mut frame[2..]);
        }
        pos += step;
    }
    if pos >= total {
        shared.playing.store(false, Ordering::Relaxed);
        pos = total;
    }
    shared.pos.store(pos.to_bits(), Ordering::Relaxed);
}

fn silence<T: Sample>(data: &mut [T]) {
    for slot in data {
        *slot = T::EQUILIBRIUM;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::Ordering;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "rustyics-audio-{}-{name}-{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn tone_wav(path: &Path, rate: u32, frames: usize) {
        let mut data = Vec::with_capacity(frames * 4);
        for frame in 0..frames {
            let time = frame as f32 / rate as f32;
            let value =
                (0.5 * (2.0 * std::f32::consts::PI * 440.0 * time).sin() * i16::MAX as f32) as i16;
            data.extend_from_slice(&value.to_le_bytes());
            data.extend_from_slice(&value.to_le_bytes());
        }
        let mut file = File::create(path).unwrap();
        file.write_all(b"RIFF").unwrap();
        file.write_all(&(36 + data.len() as u32).to_le_bytes())
            .unwrap();
        file.write_all(b"WAVEfmt ").unwrap();
        file.write_all(&16u32.to_le_bytes()).unwrap();
        file.write_all(&1u16.to_le_bytes()).unwrap();
        file.write_all(&2u16.to_le_bytes()).unwrap();
        file.write_all(&rate.to_le_bytes()).unwrap();
        file.write_all(&(rate * 4).to_le_bytes()).unwrap();
        file.write_all(&4u16.to_le_bytes()).unwrap();
        file.write_all(&16u16.to_le_bytes()).unwrap();
        file.write_all(b"data").unwrap();
        file.write_all(&(data.len() as u32).to_le_bytes()).unwrap();
        file.write_all(&data).unwrap();
    }

    fn shared_for(track: &Track) -> Arc<Shared> {
        Arc::new(Shared {
            window: Mutex::new(Window::default()),
            pos: AtomicU64::new(0f64.to_bits()),
            playing: AtomicBool::new(true),
            rate: AtomicU64::new(track.sample_rate as u64),
            total: AtomicU64::new(track.frames as u64),
            seek: AtomicU64::new(NO_SEEK),
            failed: AtomicBool::new(false),
        })
    }

    fn install(shared: &Shared, start: usize, samples: Vec<f32>) {
        if let Ok(mut window) = shared.window.lock() {
            window.start = start;
            window.samples = samples;
        }
    }

    fn window_shape(shared: &Shared) -> (usize, usize) {
        shared
            .window
            .lock()
            .map(|window| (window.start, window.len()))
            .unwrap_or((0, 0))
    }

    fn wait_for(check: impl Fn() -> bool) {
        for _ in 0..200 {
            if check() {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("timed out waiting for the audio feeder");
    }

    #[test]
    fn decodes_to_a_temp_store_and_removes_it() {
        let dir = scratch("decode");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 44_100, 4_410);

        let loaded = decode(&wav).unwrap();
        assert_eq!(loaded.track.sample_rate, 44_100);
        assert_eq!(loaded.track.frames, 4_410);
        assert!((loaded.track.duration - 0.1).abs() < 0.001);
        assert_eq!(loaded.peaks.len(), PEAK_COUNT);
        assert!(loaded.peaks.iter().any(|peak| *peak > 0.2));

        let samples = loaded.track.stereo(0, 128).unwrap();
        assert_eq!(samples.len(), 256);
        assert!(samples.iter().any(|sample| sample.abs() > 0.1));
        assert_eq!(loaded.track.mono(0, 64).len(), 64);

        let temp = loaded.track.store.path.clone();
        assert!(temp.exists());
        drop(loaded);
        assert!(!temp.exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn plays_the_loaded_window_and_stops_at_the_end() {
        let dir = scratch("fill");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 8_000, 4_000);
        let loaded = decode(&wav).unwrap();
        let shared = shared_for(&loaded.track);
        install(
            &shared,
            0,
            loaded.track.stereo(0, loaded.track.frames).unwrap(),
        );

        let mut out = vec![0.0f32; 64];
        fill(&mut out, 1, 8_000.0, &shared);
        assert!(out.iter().any(|sample| sample.abs() > 0.01));
        let pos = f64::from_bits(shared.pos.load(Ordering::Relaxed));
        assert!((pos - 64.0).abs() < 0.5, "position {pos}");

        shared
            .pos
            .store((loaded.track.frames as f64).to_bits(), Ordering::Relaxed);
        shared.playing.store(true, Ordering::Relaxed);
        fill(&mut out, 1, 8_000.0, &shared);
        assert!(!shared.playing.load(Ordering::Relaxed));
        assert_eq!(
            f64::from_bits(shared.pos.load(Ordering::Relaxed)),
            loaded.track.frames as f64
        );
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_seek_is_applied_even_while_paused() {
        let dir = scratch("seek");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 8_000, 4_000);
        let loaded = decode(&wav).unwrap();
        let shared = shared_for(&loaded.track);
        shared.playing.store(false, Ordering::Relaxed);
        install(
            &shared,
            0,
            loaded.track.stereo(0, loaded.track.frames).unwrap(),
        );

        shared.seek.store(2_000.0f64.to_bits(), Ordering::Relaxed);
        let mut out = vec![1.0f32; 32];
        fill(&mut out, 1, 8_000.0, &shared);
        assert_eq!(f64::from_bits(shared.pos.load(Ordering::Relaxed)), 2_000.0);
        assert!(out.iter().all(|sample| *sample == 0.0));
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_missing_temp_file_stops_reading() {
        let dir = scratch("missing");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 8_000, 4_000);
        let loaded = decode(&wav).unwrap();
        fs::remove_file(&loaded.track.store.path).unwrap();
        assert!(loaded.track.stereo(0, 1).is_err());
        assert!(loaded.track.mono(0, 1).is_empty());
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_reset_clears_the_window_and_the_next_fill_starts_at_zero() {
        let dir = scratch("reset");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 8_000, 4_000);
        let loaded = decode(&wav).unwrap();
        let shared = shared_for(&loaded.track);
        install(&shared, 0, loaded.track.stereo(0, 128).unwrap());
        shared.playing.store(true, Ordering::Relaxed);

        reset(&shared, 8_000, loaded.track.frames as u64);
        assert_eq!(f64::from_bits(shared.pos.load(Ordering::Relaxed)), 0.0);
        assert_eq!(
            shared.total.load(Ordering::Relaxed),
            loaded.track.frames as u64
        );
        assert_eq!(window_shape(&shared), (0, 0));
        assert!(!shared.playing.load(Ordering::Relaxed));

        // With the window cleared the callback only silences, and the playhead
        // stays at the reset position instead of the old track's position.
        let mut out = vec![1.0f32; 64];
        fill(&mut out, 1, 8_000.0, &shared);
        assert!(out.iter().all(|sample| *sample == 0.0));
        assert_eq!(f64::from_bits(shared.pos.load(Ordering::Relaxed)), 0.0);

        // A freshly loaded window plays from zero on the next callback.
        install(&shared, 0, loaded.track.stereo(0, 64).unwrap());
        shared.playing.store(true, Ordering::Relaxed);
        fill(&mut out, 1, 8_000.0, &shared);
        assert!(out.iter().any(|sample| *sample != 0.0));
        assert!(f64::from_bits(shared.pos.load(Ordering::Relaxed)) > 0.0);
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_window_boundary_silences_without_skipping() {
        let dir = scratch("boundary");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 8_000, 4_000);
        let loaded = decode(&wav).unwrap();
        let shared = shared_for(&loaded.track);
        install(&shared, 0, loaded.track.stereo(0, 32).unwrap());

        let mut out = vec![1.0f32; 64];
        fill(&mut out, 1, 8_000.0, &shared);
        assert!(out[..32].iter().any(|sample| *sample != 0.0));
        assert!(out[32..].iter().all(|sample| *sample == 0.0));
        assert_eq!(f64::from_bits(shared.pos.load(Ordering::Relaxed)), 32.0);
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn resamples_and_writes_both_channels() {
        let dir = scratch("resample");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 8_000, 4_000);
        let loaded = decode(&wav).unwrap();
        let shared = shared_for(&loaded.track);
        install(&shared, 0, loaded.track.stereo(0, 128).unwrap());

        let mut out = vec![0.0f32; 32];
        fill(&mut out, 2, 4_000.0, &shared);
        let pos = f64::from_bits(shared.pos.load(Ordering::Relaxed));
        assert!((pos - 32.0).abs() < 0.001, "position {pos}");
        assert!(out.iter().step_by(2).any(|sample| *sample != 0.0));
        assert!(out.iter().skip(1).step_by(2).any(|sample| *sample != 0.0));
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_feed_read_error_stops_and_clears_the_window() {
        let dir = scratch("feed-error");
        let wav = dir.join("tone.wav");
        tone_wav(&wav, 8_000, 4_000);
        let loaded = decode(&wav).unwrap();
        fs::remove_file(&loaded.track.store.path).unwrap();
        let shared = shared_for(&loaded.track);
        shared.playing.store(true, Ordering::Relaxed);
        let stop = Arc::new(AtomicBool::new(false));
        let handle = {
            let shared = Arc::clone(&shared);
            let track = Arc::clone(&loaded.track);
            let stop = Arc::clone(&stop);
            std::thread::spawn(move || feed(shared, track, stop))
        };

        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while !shared.failed.load(Ordering::Relaxed) && std::time::Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(shared.failed.load(Ordering::Relaxed));
        assert!(!shared.playing.load(Ordering::Relaxed));
        handle.join().unwrap();
        assert_eq!(window_shape(&shared), (0, 0));
        stop.store(true, Ordering::Relaxed);
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_feeder_loads_a_window_and_follows_the_playhead() {
        let dir = scratch("feeder");
        let wav = dir.join("long.wav");
        let rate = 8_000u32;
        let frames = rate as usize * 25;
        tone_wav(&wav, rate, frames);
        let loaded = decode(&wav).unwrap();
        let shared = shared_for(&loaded.track);
        shared.playing.store(false, Ordering::Relaxed);
        let stop = Arc::new(AtomicBool::new(false));
        let handle = std::thread::spawn({
            let shared = Arc::clone(&shared);
            let track = Arc::clone(&loaded.track);
            let stop = Arc::clone(&stop);
            move || feed(shared, track, stop)
        });

        wait_for(|| window_shape(&shared).1 > 0);
        assert_eq!(window_shape(&shared), (0, 20 * rate as usize));

        let target = frames - 2 * rate as usize;
        shared
            .pos
            .store((target as f64).to_bits(), Ordering::Relaxed);
        wait_for(|| window_shape(&shared).0 == target);
        assert_eq!(window_shape(&shared), (target, frames - target));

        stop.store(true, Ordering::Relaxed);
        handle.join().unwrap();
        drop(loaded);
        let _ = fs::remove_dir_all(&dir);
    }
}

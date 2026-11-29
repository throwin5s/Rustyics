//! Decoding and playback for the Windows app.
//!
//! A track is decoded once into interleaved stereo floats. The same buffer feeds
//! the waveform, the analyzer and the output callback, which steps through it at
//! the ratio between the file and the sound card so any device rate plays at the
//! right speed. Seeking is therefore just a position change.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, Sample, SampleFormat, SizedSample, StreamConfig};
use rustyics_core::peaks::Peaks;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::DecoderOptions;
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

const PEAK_COUNT: usize = 720;

pub struct Track {
    /// Interleaved left/right pairs.
    pub samples: Vec<f32>,
    pub sample_rate: u32,
    pub frames: usize,
    pub duration: f64,
}

pub struct Loaded {
    pub track: Arc<Track>,
    pub peaks: Vec<f32>,
}

pub fn decode(path: &Path) -> Result<Loaded, String> {
    let file = std::fs::File::open(path)
        .map_err(|error| format!("Could not open {}: {error}", path.display()))?;
    let source = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(extension) = path.extension().and_then(|value| value.to_str()) {
        hint.with_extension(extension);
    }
    let probed = symphonia::default::get_probe()
        .format(&hint, source, &FormatOptions::default(), &MetadataOptions::default())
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

    let mut stereo: Vec<f32> = Vec::new();
    loop {
        let packet = match format.next_packet() {
            Ok(packet) => packet,
            Err(SymphoniaError::IoError(error))
                if error.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break
            }
            Err(SymphoniaError::ResetRequired) => break,
            Err(error) => return Err(format!("Could not read {}: {error}", path.display())),
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(decoded) => decoded,
            Err(SymphoniaError::DecodeError(_)) => continue,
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
        for frame in 0..frames {
            let base = frame * channels;
            let left = data.get(base).copied().unwrap_or(0.0);
            let right = if channels > 1 {
                data.get(base + 1).copied().unwrap_or(left)
            } else {
                left
            };
            stereo.push(left);
            stereo.push(right);
        }
    }

    if stereo.is_empty() {
        return Err(format!("{} has no playable audio in it.", path.display()));
    }
    let frames = stereo.len() / 2;
    let track = Arc::new(Track {
        samples: stereo,
        sample_rate,
        frames,
        duration: frames as f64 / sample_rate as f64,
    });
    let peaks = peaks(&track);
    Ok(Loaded { track, peaks })
}

fn peaks(track: &Track) -> Vec<f32> {
    let mut accumulator = Peaks::new(track.frames as i64, PEAK_COUNT);
    let mut left = Vec::with_capacity(65_536);
    let mut right = Vec::with_capacity(65_536);
    for start in (0..track.frames).step_by(65_536) {
        let end = (start + 65_536).min(track.frames);
        left.clear();
        right.clear();
        for frame in start..end {
            left.push(track.samples[frame * 2]);
            right.push(track.samples[frame * 2 + 1]);
        }
        accumulator.push(&[&left, &right], end - start);
    }
    let mut out = vec![0.0f32; PEAK_COUNT];
    accumulator.render(&mut out);
    out
}

struct Shared {
    track: Mutex<Option<Arc<Track>>>,
    pos: AtomicU64,
    playing: AtomicBool,
}

pub struct Player {
    _stream: cpal::Stream,
    shared: Arc<Shared>,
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
            track: Mutex::new(None),
            pos: AtomicU64::new(0),
            playing: AtomicBool::new(false),
        });
        let stream = match sample_format {
            SampleFormat::F32 => build::<f32>(&device, &config, shared.clone())
                .map_err(|error| format!("Could not open audio playback: {error}")),
            SampleFormat::I16 => build::<i16>(&device, &config, shared.clone())
                .map_err(|error| format!("Could not open audio playback: {error}")),
            SampleFormat::U16 => build::<u16>(&device, &config, shared.clone())
                .map_err(|error| format!("Could not open audio playback: {error}")),
            other => Err(format!("This computer's audio format ({other:?}) is not supported.")),
        }?;
        stream
            .play()
            .map_err(|error| format!("Could not start audio playback: {error}"))?;
        Ok(Self { _stream: stream, shared })
    }

    pub fn load(&self, track: Arc<Track>) {
        if let Ok(mut current) = self.shared.track.lock() {
            *current = Some(track);
        }
        self.shared.pos.store(0f64.to_bits(), Ordering::Relaxed);
        self.shared.playing.store(false, Ordering::Relaxed);
    }

    pub fn unload(&self) {
        if let Ok(mut current) = self.shared.track.lock() {
            *current = None;
        }
        self.shared.pos.store(0f64.to_bits(), Ordering::Relaxed);
        self.shared.playing.store(false, Ordering::Relaxed);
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

    pub fn position(&self) -> f64 {
        let frames = f64::from_bits(self.shared.pos.load(Ordering::Relaxed));
        let rate = self
            .shared
            .track
            .lock()
            .ok()
            .and_then(|current| current.as_ref().map(|track| track.sample_rate))
            .unwrap_or(1);
        frames / rate as f64
    }

    pub fn seek(&self, seconds: f64) {
        let Ok(current) = self.shared.track.lock() else { return };
        let Some(track) = current.as_ref() else { return };
        let target = (seconds.max(0.0) * track.sample_rate as f64).min(track.frames as f64);
        self.shared.pos.store(target.to_bits(), Ordering::Relaxed);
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
    let track = shared.track.lock().ok().and_then(|current| current.clone());
    let Some(track) = track else {
        silence(data);
        return;
    };
    if !shared.playing.load(Ordering::Relaxed) {
        silence(data);
        return;
    }
    let frames = track.frames;
    let mut pos = f64::from_bits(shared.pos.load(Ordering::Relaxed));
    if pos >= frames as f64 {
        silence(data);
        shared.playing.store(false, Ordering::Relaxed);
        shared.pos.store((frames as f64).to_bits(), Ordering::Relaxed);
        return;
    }
    let step = track.sample_rate as f64 / device_rate;
    for frame in data.chunks_mut(channels.max(1)) {
        if pos >= frames as f64 {
            silence(frame);
            continue;
        }
        let index = pos as usize;
        let next = (index + 1).min(frames - 1);
        let fraction = pos - index as f64;
        let left = track.samples[index * 2] as f64 * (1.0 - fraction)
            + track.samples[next * 2] as f64 * fraction;
        let right = track.samples[index * 2 + 1] as f64 * (1.0 - fraction)
            + track.samples[next * 2 + 1] as f64 * fraction;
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
    if pos >= frames as f64 {
        shared.playing.store(false, Ordering::Relaxed);
        pos = frames as f64;
    }
    shared.pos.store(pos.to_bits(), Ordering::Relaxed);
}

fn silence<T: Sample>(data: &mut [T]) {
    for slot in data {
        *slot = T::EQUILIBRIUM;
    }
}

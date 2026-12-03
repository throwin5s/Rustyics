//! Approximate tempo and key estimation for the Windows app.
//!
//! Playback reads bounded windows from a temporary PCM file, so this reads three
//! spans spread across that file: a long intro or a quiet ending does not decide
//! the tempo and key on its own. Like the macOS analyzer it is a suggestion, not
//! a verdict: half-time and relative keys are common mistakes on real recordings.

use crate::audio::Track;
use std::f64::consts::PI;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Analysis {
    pub bpm: Option<f64>,
    pub key: Option<String>,
}

/// Up to three thirty-second spans: the opening, the middle and the close.
fn sample(track: &Track) -> Vec<f32> {
    let span = 30 * track.sample_rate as usize;
    if span == 0 || track.frames <= span * 3 {
        return track.mono(0, track.frames);
    }
    let mut samples = Vec::with_capacity(span * 3);
    for start in [0, track.frames / 2 - span / 2, track.frames - span] {
        samples.extend(track.mono(start, span));
    }
    samples
}

pub fn analyze(track: &Track) -> Analysis {
    let samples = sample(track);
    Analysis {
        bpm: estimate_bpm(&samples, track.sample_rate),
        key: estimate_key(&samples, track.sample_rate),
    }
}

/// Onset strength autocorrelation, folded into 70..180 BPM.
pub fn estimate_bpm(samples: &[f32], rate: u32) -> Option<f64> {
    const HOP: usize = 512;
    if rate == 0 || samples.len() < rate as usize * 4 {
        return None;
    }
    let frames = samples.len() / HOP;
    let mut energy = Vec::with_capacity(frames);
    for frame in 0..frames {
        let chunk = &samples[frame * HOP..(frame + 1) * HOP];
        energy.push(
            chunk
                .iter()
                .map(|value| (*value as f64) * (*value as f64))
                .sum::<f64>(),
        );
    }
    let onset: Vec<f64> = energy
        .windows(2)
        .map(|pair| (pair[1] - pair[0]).max(0.0))
        .collect();
    if onset.len() < 64 {
        return None;
    }
    let frame_rate = rate as f64 / HOP as f64;
    let min_lag = (frame_rate * 60.0 / 200.0).floor().max(2.0) as usize;
    let max_lag = ((frame_rate * 60.0 / 60.0).ceil() as usize).min(onset.len() / 2);
    if min_lag >= max_lag {
        return None;
    }
    let mean = onset.iter().sum::<f64>() / onset.len() as f64;
    let centered: Vec<f64> = onset.iter().map(|value| (value - mean).max(0.0)).collect();
    let mut scores = Vec::with_capacity(max_lag - min_lag + 1);
    for lag in min_lag..=max_lag {
        let mut total = 0.0;
        for index in lag..centered.len() {
            total += centered[index] * centered[index - lag];
        }
        scores.push(total / (centered.len() - lag) as f64);
    }
    let (best, _) = scores.iter().enumerate().max_by(|left, right| {
        left.1
            .partial_cmp(right.1)
            .unwrap_or(std::cmp::Ordering::Equal)
    })?;
    let mut lag = (min_lag + best) as f64;
    if best > 0 && best + 1 < scores.len() {
        let (before, peak, after) = (scores[best - 1], scores[best], scores[best + 1]);
        let denominator = before - 2.0 * peak + after;
        if denominator.abs() > 1e-9 {
            lag += (0.5 * (before - after) / denominator).clamp(-0.5, 0.5);
        }
    }
    let mut bpm = 60.0 * frame_rate / lag;
    while bpm < 70.0 {
        bpm *= 2.0;
    }
    while bpm > 180.0 {
        bpm /= 2.0;
    }
    Some((bpm * 10.0).round() / 10.0)
}

/// Chroma by Goertzel over four octaves, correlated with the Krumhansl
/// major/minor profiles.
pub fn estimate_key(samples: &[f32], rate: u32) -> Option<String> {
    const WINDOW: usize = 4096;
    if rate < 8000 || samples.len() < WINDOW * 4 {
        return None;
    }
    let hann: Vec<f32> = (0..WINDOW)
        .map(|index| {
            let phase = 2.0 * PI * index as f64 / (WINDOW - 1) as f64;
            (0.5 - 0.5 * phase.cos()) as f32
        })
        .collect();
    let mut chroma = [0.0f64; 12];
    let mut start = 0;
    while start + WINDOW <= samples.len() {
        let windowed: Vec<f32> = samples[start..start + WINDOW]
            .iter()
            .zip(&hann)
            .map(|(sample, weight)| sample * weight)
            .collect();
        let mut frame = [0.0f64; 12];
        for midi in 36..=83 {
            let frequency = 440.0 * 2f64.powf((midi as f64 - 69.0) / 12.0);
            if frequency > rate as f64 * 0.45 {
                continue;
            }
            let power = goertzel(&windowed, frequency, rate as f64);
            frame[(midi % 12) as usize] += power.sqrt();
        }
        let total: f64 = frame.iter().sum();
        if total > 1e-9 {
            for (slot, value) in chroma.iter_mut().zip(frame) {
                *slot += value / total;
            }
        }
        start += WINDOW;
    }
    let total: f64 = chroma.iter().sum();
    if total <= 1e-9 {
        return None;
    }

    const MAJOR: [f64; 12] = [
        6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88,
    ];
    const MINOR: [f64; 12] = [
        6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17,
    ];
    const NAMES: [&str; 12] = [
        "C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B",
    ];

    let mean = total / 12.0;
    let centered: Vec<f64> = chroma.iter().map(|value| value - mean).collect();
    let mut best = f64::NEG_INFINITY;
    let mut winner = None;
    for root in 0..12 {
        for (profile, mode) in [(MAJOR, "major"), (MINOR, "minor")] {
            let profile_mean = profile.iter().sum::<f64>() / 12.0;
            let weights: Vec<f64> = profile.iter().map(|value| value - profile_mean).collect();
            let norm = weights
                .iter()
                .map(|value| value * value)
                .sum::<f64>()
                .sqrt();
            if norm <= 0.0 {
                continue;
            }
            let score = (0..12)
                .map(|step| centered[(step + root) % 12] * weights[step])
                .sum::<f64>()
                / norm;
            if score > best {
                best = score;
                winner = Some(format!("{} {mode}", NAMES[root]));
            }
        }
    }
    winner
}

fn goertzel(samples: &[f32], frequency: f64, rate: f64) -> f64 {
    let omega = 2.0 * PI * frequency / rate;
    let coefficient = 2.0 * omega.cos();
    let mut previous = 0.0;
    let mut older = 0.0;
    for sample in samples {
        let current = *sample as f64 + coefficient * previous - older;
        older = previous;
        previous = current;
    }
    previous * previous + older * older - coefficient * previous * older
}

/// The scale and relative key shown under the Key field.
pub fn key_reference(text: &str) -> Option<String> {
    let value = text.trim().replace('♯', "#").replace('♭', "b");
    let first = value.chars().next()?;
    if !"ABCDEFGabcdefg".contains(first) {
        return None;
    }
    let mut root = first.to_ascii_uppercase().to_string();
    let mut rest = value[first.len_utf8()..].to_string();
    if rest.starts_with('#') || rest.starts_with('b') {
        root.push(rest.remove(0));
    }
    let mode = rest.trim().to_lowercase();
    if !["", "major", "maj", "minor", "min", "m"].contains(&mode.as_str()) {
        return None;
    }
    let index = match root.as_str() {
        "C" | "B#" => 0,
        "C#" | "Db" => 1,
        "D" => 2,
        "D#" | "Eb" => 3,
        "E" | "Fb" => 4,
        "F" | "E#" => 5,
        "F#" | "Gb" => 6,
        "G" => 7,
        "G#" | "Ab" => 8,
        "A" => 9,
        "A#" | "Bb" => 10,
        "B" | "Cb" => 11,
        _ => return None,
    };
    let minor = ["minor", "min", "m"].contains(&mode.as_str());
    const NAMES: [&str; 12] = [
        "C", "C#/Db", "D", "D#/Eb", "E", "F", "F#/Gb", "G", "G#/Ab", "A", "A#/Bb", "B",
    ];
    let steps = if minor {
        [0, 2, 3, 5, 7, 8, 10]
    } else {
        [0, 2, 4, 5, 7, 9, 11]
    };
    let scale: Vec<&str> = steps
        .iter()
        .map(|step| NAMES[(index + step) % 12])
        .collect();
    let relative = NAMES[(index + if minor { 3 } else { 9 }) % 12];
    Some(format!(
        "{}  |  Relative {}: {relative}",
        scale.join(" · "),
        if minor { "major" } else { "minor" }
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clicks(bpm: f64) -> Vec<f32> {
        let rate = 44_100;
        let mut samples = vec![0.0f32; rate * 12];
        let interval = 60.0 / bpm * rate as f64;
        let mut beat = 0;
        while (beat as f64 * interval) as usize + 700 < samples.len() {
            let at = (beat as f64 * interval) as usize;
            for offset in 0..600 {
                let decay = (-(offset as f32) / 70.0).exp();
                samples[at + offset] += (offset as f32 * 0.4).sin() * decay * 0.8;
            }
            beat += 1;
        }
        samples
    }

    #[test]
    fn tempo_of_a_click_track() {
        let bpm = estimate_bpm(&clicks(128.0), 44_100).unwrap();
        assert!((bpm - 128.0).abs() < 3.0, "estimated {bpm}");
    }

    #[test]
    fn key_of_a_major_triad() {
        let rate = 44_100u32;
        let mut samples = vec![0.0f32; rate as usize * 4];
        for (index, sample) in samples.iter_mut().enumerate() {
            let time = index as f64 / rate as f64;
            *sample = (0.2 * (2.0 * PI * 261.63 * time).sin()
                + 0.2 * (2.0 * PI * 329.63 * time).sin()
                + 0.2 * (2.0 * PI * 392.00 * time).sin()) as f32;
        }
        assert_eq!(estimate_key(&samples, rate), Some("C major".into()));
    }

    #[test]
    fn key_reference_reads_aliases() {
        let reference = key_reference("f#m").unwrap();
        assert!(reference.starts_with("F#/Gb · G#/Ab · A · B · C#/Db · D · E"));
        assert!(reference.ends_with("Relative major: A"));
        assert!(key_reference("H minor").is_none());
        assert!(key_reference("C lydian").is_none());
    }
}

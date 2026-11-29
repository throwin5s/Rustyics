//! Waveform peaks.
//!
//! The app decodes the audio with AVFoundation and pushes the samples here in
//! chunks, because a five minute stereo file is far too big to hold as one
//! array. The core keeps one peak per bucket and normalises them when the
//! drawing asks for them.

pub struct Peaks {
    buckets: Vec<f32>,
    total_frames: i64,
    cursor: i64,
}

impl Peaks {
    pub fn new(total_frames: i64, buckets: usize) -> Self {
        Self {
            buckets: vec![0.0; buckets.max(1)],
            total_frames: total_frames.max(1),
            cursor: 0,
        }
    }

    /// One peak per frame: the loudest of that frame's channels.
    pub fn push(&mut self, planes: &[&[f32]], frames: usize) {
        let count = self.buckets.len() as i64;
        for frame in 0..frames {
            let index = self.cursor + frame as i64;
            if index >= self.total_frames {
                break;
            }
            let mut peak = 0.0f32;
            for plane in planes {
                if let Some(sample) = plane.get(frame) {
                    let value = sample.abs();
                    if value > peak {
                        peak = value;
                    }
                }
            }
            let bucket = (index * count / self.total_frames).clamp(0, count - 1) as usize;
            if peak > self.buckets[bucket] {
                self.buckets[bucket] = peak;
            }
        }
        self.cursor += frames as i64;
    }

    /// Copies the peaks into `out`, scaled so the loudest one is 1.0.
    pub fn render(&self, out: &mut [f32]) -> usize {
        let count = out.len().min(self.buckets.len());
        let loudest = self.buckets.iter().copied().fold(0.0f32, f32::max);
        let scale = if loudest > 0.0 { 1.0 / loudest } else { 0.0 };
        for (index, slot) in out.iter_mut().take(count).enumerate() {
            *slot = (self.buckets[index] * scale).clamp(0.0, 1.0);
        }
        count
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn buckets_hold_one_peak_and_scale_to_the_loudest() {
        let mut peaks = Peaks::new(8, 4);
        let samples = [0.0, 0.25, 0.0, 0.0, 0.5, 0.0, 0.1, 0.0];
        peaks.push(&[&samples], 8);
        let mut out = [0.0f32; 4];
        assert_eq!(peaks.render(&mut out), 4);
        // Quiet file: the loudest bucket (0.5) still draws full height.
        assert_eq!(out, [0.5, 0.0, 1.0, 0.2]);
    }

    #[test]
    fn channels_are_mixed_by_peak() {
        let mut peaks = Peaks::new(4, 2);
        let left = [0.1f32, 0.2, 0.3, 0.4];
        let right = [0.4f32, 0.1, 0.0, 0.2];
        peaks.push(&[&left, &right], 4);
        let mut out = [0.0f32; 2];
        peaks.render(&mut out);
        assert_eq!(out, [1.0, 1.0]);
    }

    #[test]
    fn samples_past_the_end_are_ignored() {
        let mut peaks = Peaks::new(2, 2);
        let samples = [0.5f32, 0.5, 0.5, 0.5];
        peaks.push(&[&samples], 4);
        let mut out = [0.0f32; 2];
        peaks.render(&mut out);
        assert_eq!(out, [1.0, 1.0]);
    }

    #[test]
    fn a_silent_file_draws_flat() {
        let mut peaks = Peaks::new(4, 3);
        peaks.push(&[&[0.0f32; 4]], 4);
        let mut out = [0.0f32; 3];
        peaks.render(&mut out);
        assert_eq!(out, [0.0, 0.0, 0.0]);
    }
}

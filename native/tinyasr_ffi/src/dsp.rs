//! Far-field conference audio pre-conditioning for 16 kHz mono float32 speech.
//!
//! Uses a 2-second block lookahead RMS normalizer (plus 85 Hz Butterworth high-pass filter)
//! instead of fast per-sample compression so:
//! - Word #1 at t=0s gets full gain immediately (no AGC cold-start clipping).
//! - Natural syllable amplitude envelopes stay undistorted for Zipformer log-mel features.
//! - Quiet far-away speakers (-42 dBFS) are lifted cleanly into Silero VAD's active range
//!   without clipping nearby loud speakers.

pub struct ConferenceAudioEnhancer {
    // 2nd-order Butterworth HPF @ 85 Hz (fs = 16000 Hz)
    hp_b0: f32,
    hp_b1: f32,
    hp_b2: f32,
    hp_a1: f32,
    hp_a2: f32,
    hp_x1: f32,
    hp_x2: f32,
    hp_y1: f32,
    hp_y2: f32,

    prev_gain: f32,
    max_gain: f32,
    target_rms: f32,
    min_rms_gate: f32,
}

impl ConferenceAudioEnhancer {
    pub fn new_16k() -> Self {
        Self::with_mode(1)
    }

    /// `mode = 1`: balanced conference boost (+26.8 dB max).
    /// `mode = 2`: ultra far-field boost (+34 dB max, lower silence gate for very quiet voices).
    pub fn with_mode(mode: i32) -> Self {
        let fs = 16_000.0f64;
        let fc = 85.0f64;
        let k = (std::f64::consts::PI * fc / fs).tan();
        let k2 = k * k;
        let sqrt2_k = std::f64::consts::SQRT_2 * k;
        let norm = 1.0 / (1.0 + sqrt2_k + k2);

        let (max_gain, target_rms, min_rms_gate) = if mode >= 2 {
            (50.0, 0.18, 0.0001)
        } else {
            (22.0, 0.12, 0.0005)
        };

        Self {
            hp_b0: norm as f32,
            hp_b1: (-2.0 * norm) as f32,
            hp_b2: norm as f32,
            hp_a1: (2.0 * (k2 - 1.0) * norm) as f32,
            hp_a2: ((1.0 - sqrt2_k + k2) * norm) as f32,
            hp_x1: 0.0,
            hp_x2: 0.0,
            hp_y1: 0.0,
            hp_y2: 0.0,

            prev_gain: 1.0,
            max_gain,
            target_rms,
            min_rms_gate,
        }
    }

    pub fn set_mode(&mut self, mode: i32) {
        if mode >= 2 {
            self.max_gain = 50.0;
            self.target_rms = 0.18;
            self.min_rms_gate = 0.0001;
        } else {
            self.max_gain = 22.0;
            self.target_rms = 0.12;
            self.min_rms_gate = 0.0005;
        }
    }

    /// Enhances a chunk (ideally 1-2s of 16 kHz mono audio) in place with steady block gain.
    pub fn process_in_place(&mut self, samples: &mut [f32]) {
        if samples.is_empty() {
            return;
        }

        // 1) High-pass filter (85 Hz) to eliminate DC offset & table/AC rumble
        let mut sum_sq = 0.0f64;
        let mut peak = 0.0f32;
        for s in samples.iter_mut() {
            let x = *s;
            let y = self.hp_b0 * x
                + self.hp_b1 * self.hp_x1
                + self.hp_b2 * self.hp_x2
                - self.hp_a1 * self.hp_y1
                - self.hp_a2 * self.hp_y2;
            self.hp_x2 = self.hp_x1;
            self.hp_x1 = x;
            self.hp_y2 = self.hp_y1;
            self.hp_y1 = y;
            *s = y;
            sum_sq += (y as f64) * (y as f64);
            let ay = y.abs();
            if ay > peak {
                peak = ay;
            }
        }

        let rms = (sum_sq / samples.len() as f64).sqrt() as f32;

        // 2) Compute clean steady gain for this block
        // Ignore dead silence (< -66 dBFS) so pure silence stays silent.
        let target_gain = if rms < self.min_rms_gate || peak < self.min_rms_gate * 3.0 {
            1.0
        } else {
            let rms_gain = (self.target_rms / rms).clamp(1.0, self.max_gain);
            let peak_cap = (0.90 / peak).clamp(0.5, self.max_gain);
            rms_gain.min(peak_cap)
        };

        // 3) Smoothly ramp over first 50 ms (800 samples) from prev_gain -> target_gain,
        // then hold steady for the rest of the block so speech dynamics stay natural!
        let ramp = samples.len().min(800);
        let g0 = if self.prev_gain == 1.0 && target_gain > 2.0 {
            // Instant first-block lock-in so word #1 is never clipped
            target_gain
        } else {
            self.prev_gain
        };
        for (i, s) in samples.iter_mut().enumerate() {
            let g = if i < ramp {
                let t = i as f32 / ramp as f32;
                g0 + t * (target_gain - g0)
            } else {
                target_gain
            };
            *s = (*s * g).clamp(-0.98, 0.98);
        }
        self.prev_gain = target_gain;
    }
}

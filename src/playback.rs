//! Native audio output. Network and decoding work never run on the UI thread.
use rodio::{Decoder, OutputStream, OutputStreamBuilder, Sink, Source};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    f32::consts::TAU,
    fs::{self, File},
    io::{self, Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering},
        mpsc::{self, Receiver, Sender},
        Arc, Condvar, Mutex, OnceLock,
    },
    time::{Duration, Instant},
};

/// Number of perceptual frequency bands exported to the Flutter visualizer.
pub const SPECTRUM_BANDS: usize = 32;
/// Radix-2 FFT window length (~11.6 ms at 44.1 kHz, stack-allocated 4 KiB).
const FFT_SIZE: usize = 512;
/// Only run FFT every Nth window (~21.5 Hz at 44.1 kHz) to match UI refresh and cut CPU by 4x.
const FFT_WINDOW_STRIDE: u8 = 4;
/// Skip FFT completely when UI hasn't polled `sf_spectrum` within this window (minimized/tray/off).
const SPECTRUM_ACTIVE_TTL_MS: u64 = 1000;
/// Update rolling RMS gain every N samples (cuts per-sample `sqrt()` calls by 64x with <1ms response).
const RMS_DECIMATE_SAMPLES: u8 = 64;
/// Minimum buffered bytes before progressive playback starts (~256 KiB ≈ 10-16s of audio).
const PROGRESSIVE_START_BYTES: u64 = 256 * 1024;
/// Chunk size for progressive YouTube range downloads after the initial fast-start slice.
const PROGRESSIVE_CHUNK_BYTES: u64 = 1024 * 1024;
const STREAM_PREFIX: &str = "sf-stream:";

fn monotonic_ms() -> u64 {
    static EPOCH: OnceLock<Instant> = OnceLock::new();
    EPOCH.get_or_init(Instant::now).elapsed().as_millis() as u64
}

fn hann_window() -> &'static [f32; FFT_SIZE] {
    static LUT: OnceLock<[f32; FFT_SIZE]> = OnceLock::new();
    LUT.get_or_init(|| {
        let denom = (FFT_SIZE - 1) as f32;
        std::array::from_fn(|i| 0.5 * (1.0 - (TAU * i as f32 / denom).cos()))
    })
}

fn band_ranges() -> &'static [(usize, usize, f32); SPECTRUM_BANDS] {
    static LUT: OnceLock<[(usize, usize, f32); SPECTRUM_BANDS]> = OnceLock::new();
    LUT.get_or_init(|| {
        let max_bin = (FFT_SIZE / 2 - 1) as f32;
        std::array::from_fn(|band_idx| {
            let t0 = band_idx as f32 / SPECTRUM_BANDS as f32;
            let t1 = (band_idx + 1) as f32 / SPECTRUM_BANDS as f32;
            let lo = (max_bin.powf(t0)).floor().max(1.0) as usize;
            let hi = (max_bin.powf(t1))
                .ceil()
                .max((lo + 1) as f32)
                .min(max_bin) as usize;
            let scale = (1.0 + t0 * 2.2) / (FFT_SIZE as f32 * 0.14);
            (lo, hi, scale)
        })
    })
}

fn fft_stage_twiddles() -> &'static [(f32, f32); 9] {
    static LUT: OnceLock<[(f32, f32); 9]> = OnceLock::new();
    LUT.get_or_init(|| {
        std::array::from_fn(|stage| {
            let len = 2usize << stage;
            let angle = -TAU / len as f32;
            angle.sin_cos()
        })
    })
}

/// Lock-free real-time DSP parameters shared between `AudioPlayer` and `NormalizedSource`.
pub struct DspParams {
    bass_db: AtomicU32,
    treble_db: AtomicU32,
    reverb_mix: AtomicU32,
    spatial_width: AtomicU32,
    trim_silence: AtomicBool,
    revision: AtomicU32,
}

impl DspParams {
    pub fn new() -> Self {
        Self {
            bass_db: AtomicU32::new(0.0f32.to_bits()),
            treble_db: AtomicU32::new(0.0f32.to_bits()),
            reverb_mix: AtomicU32::new(0.0f32.to_bits()),
            spatial_width: AtomicU32::new(1.0f32.to_bits()),
            trim_silence: AtomicBool::new(true),
            revision: AtomicU32::new(1),
        }
    }

    pub fn update(
        &self,
        bass_db: f32,
        treble_db: f32,
        reverb_mix: f32,
        spatial_width: f32,
        trim_silence: bool,
    ) {
        self.bass_db
            .store(bass_db.clamp(0.0, 9.0).to_bits(), Ordering::Relaxed);
        self.treble_db
            .store(treble_db.clamp(-4.0, 6.0).to_bits(), Ordering::Relaxed);
        self.reverb_mix
            .store(reverb_mix.clamp(0.0, 0.65).to_bits(), Ordering::Relaxed);
        self.spatial_width
            .store(spatial_width.clamp(0.5, 1.8).to_bits(), Ordering::Relaxed);
        self.trim_silence.store(trim_silence, Ordering::Relaxed);
        self.revision.fetch_add(1, Ordering::Release);
    }

    #[inline]
    fn snapshot(&self) -> (u32, f32, f32, f32, f32) {
        let rev = self.revision.load(Ordering::Acquire);
        (
            rev,
            f32::from_bits(self.bass_db.load(Ordering::Relaxed)),
            f32::from_bits(self.treble_db.load(Ordering::Relaxed)),
            f32::from_bits(self.reverb_mix.load(Ordering::Relaxed)),
            f32::from_bits(self.spatial_width.load(Ordering::Relaxed)),
        )
    }

    #[inline]
    fn trim_silence(&self) -> bool {
        self.trim_silence.load(Ordering::Relaxed)
    }
}

#[derive(Clone, Copy)]
struct BiquadCoeffs {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
}

impl BiquadCoeffs {
    const BYPASS: Self = Self {
        b0: 1.0,
        b1: 0.0,
        b2: 0.0,
        a1: 0.0,
        a2: 0.0,
    };

    fn low_shelf(sample_rate: f32, freq_hz: f32, gain_db: f32) -> Self {
        if gain_db.abs() < 0.05 {
            return Self::BYPASS;
        }
        let sr = sample_rate.max(8_000.0);
        let a = 10.0f32.powf(gain_db / 40.0);
        let w0 = TAU * (freq_hz.min(sr * 0.42)) / sr;
        let (sin_w, cos_w) = w0.sin_cos();
        let alpha = sin_w / 2.0 * std::f32::consts::SQRT_2;
        let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;
        let a0 = (a + 1.0) + (a - 1.0) * cos_w + two_sqrt_a_alpha;
        let inv_a0 = 1.0 / a0;
        Self {
            b0: (a * ((a + 1.0) - (a - 1.0) * cos_w + two_sqrt_a_alpha)) * inv_a0,
            b1: (2.0 * a * ((a - 1.0) - (a + 1.0) * cos_w)) * inv_a0,
            b2: (a * ((a + 1.0) - (a - 1.0) * cos_w - two_sqrt_a_alpha)) * inv_a0,
            a1: (-2.0 * ((a - 1.0) + (a + 1.0) * cos_w)) * inv_a0,
            a2: ((a + 1.0) + (a - 1.0) * cos_w - two_sqrt_a_alpha) * inv_a0,
        }
    }

    fn high_shelf(sample_rate: f32, freq_hz: f32, gain_db: f32) -> Self {
        if gain_db.abs() < 0.05 {
            return Self::BYPASS;
        }
        let sr = sample_rate.max(8_000.0);
        let a = 10.0f32.powf(gain_db / 40.0);
        let w0 = TAU * (freq_hz.min(sr * 0.42)) / sr;
        let (sin_w, cos_w) = w0.sin_cos();
        let alpha = sin_w / 2.0 * std::f32::consts::SQRT_2;
        let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;
        let a0 = (a + 1.0) - (a - 1.0) * cos_w + two_sqrt_a_alpha;
        let inv_a0 = 1.0 / a0;
        Self {
            b0: (a * ((a + 1.0) + (a - 1.0) * cos_w + two_sqrt_a_alpha)) * inv_a0,
            b1: (-2.0 * a * ((a - 1.0) + (a + 1.0) * cos_w)) * inv_a0,
            b2: (a * ((a + 1.0) + (a - 1.0) * cos_w - two_sqrt_a_alpha)) * inv_a0,
            a1: (2.0 * ((a - 1.0) - (a + 1.0) * cos_w)) * inv_a0,
            a2: ((a + 1.0) - (a - 1.0) * cos_w - two_sqrt_a_alpha) * inv_a0,
        }
    }
}

#[derive(Clone, Copy, Default)]
struct BiquadState {
    z1: f32,
    z2: f32,
}

impl BiquadState {
    #[inline]
    fn process(&mut self, x: f32, c: &BiquadCoeffs) -> f32 {
        let y = c.b0 * x + self.z1;
        self.z1 = c.b1 * x - c.a1 * y + self.z2;
        self.z2 = c.b2 * x - c.a2 * y;
        y
    }

    fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }
}

struct CombFilter {
    buf: Vec<f32>,
    idx: usize,
    filter_store: f32,
}

impl CombFilter {
    fn new(len: usize) -> Self {
        Self {
            buf: vec![0.0; len.max(16)],
            idx: 0,
            filter_store: 0.0,
        }
    }

    #[inline]
    fn process(&mut self, input: f32) -> f32 {
        let output = self.buf[self.idx];
        // One-pole lowpass damping gives a warm, velvety hall tail.
        self.filter_store = output * 0.68 + self.filter_store * 0.32;
        self.buf[self.idx] = input + self.filter_store * 0.80;
        self.idx += 1;
        if self.idx >= self.buf.len() {
            self.idx = 0;
        }
        output
    }

    fn clear(&mut self) {
        self.buf.fill(0.0);
        self.filter_store = 0.0;
    }
}

struct AllpassFilter {
    buf: Vec<f32>,
    idx: usize,
}

impl AllpassFilter {
    fn new(len: usize) -> Self {
        Self {
            buf: vec![0.0; len.max(16)],
            idx: 0,
        }
    }

    #[inline]
    fn process(&mut self, input: f32) -> f32 {
        let buffered = self.buf[self.idx];
        let output = -input + buffered;
        self.buf[self.idx] = input + buffered * 0.5;
        self.idx += 1;
        if self.idx >= self.buf.len() {
            self.idx = 0;
        }
        output
    }

    fn clear(&mut self) {
        self.buf.fill(0.0);
    }
}

/// Compact Freeverb-inspired stereo reverb, allocated lazily only when `reverb_mix > 0`.
struct StereoReverb {
    combs_l: [CombFilter; 4],
    combs_r: [CombFilter; 4],
    allpass_l: [AllpassFilter; 2],
    allpass_r: [AllpassFilter; 2],
}

impl StereoReverb {
    fn new(sample_rate: u32) -> Self {
        let scale = (sample_rate.max(8_000) as f32) / 44_100.0;
        let s = |base: usize| ((base as f32 * scale).round() as usize).max(16);
        const SPREAD: usize = 23;
        Self {
            combs_l: [
                CombFilter::new(s(1116)),
                CombFilter::new(s(1188)),
                CombFilter::new(s(1277)),
                CombFilter::new(s(1356)),
            ],
            combs_r: [
                CombFilter::new(s(1116 + SPREAD)),
                CombFilter::new(s(1188 + SPREAD)),
                CombFilter::new(s(1277 + SPREAD)),
                CombFilter::new(s(1356 + SPREAD)),
            ],
            allpass_l: [AllpassFilter::new(s(556)), AllpassFilter::new(s(441))],
            allpass_r: [
                AllpassFilter::new(s(556 + SPREAD)),
                AllpassFilter::new(s(441 + SPREAD)),
            ],
        }
    }

    #[inline]
    fn process_stereo(&mut self, l: f32, r: f32, mix: f32) -> (f32, f32) {
        let mono_in = (l + r) * 0.14;
        let mut wet_l = 0.0f32;
        let mut wet_r = 0.0f32;
        for c in &mut self.combs_l {
            wet_l += c.process(mono_in);
        }
        for c in &mut self.combs_r {
            wet_r += c.process(mono_in);
        }
        for ap in &mut self.allpass_l {
            wet_l = ap.process(wet_l);
        }
        for ap in &mut self.allpass_r {
            wet_r = ap.process(wet_r);
        }
        let dry = 1.0 - mix * 0.42;
        (l * dry + wet_l * mix, r * dry + wet_r * mix)
    }

    fn clear(&mut self) {
        for c in &mut self.combs_l {
            c.clear();
        }
        for c in &mut self.combs_r {
            c.clear();
        }
        for ap in &mut self.allpass_l {
            ap.clear();
        }
        for ap in &mut self.allpass_r {
            ap.clear();
        }
    }
}

/// Smooth C1 soft-clipper: bit-transparent below 0.85, warm analog limiting up to 1.0.
#[inline]
fn soft_clip(x: f32) -> f32 {
    let ax = x.abs();
    if ax <= 0.85 {
        x
    } else {
        let over = (ax - 0.85) / 0.15;
        x.signum() * (0.85 + 0.15 * (over / (1.0 + over)))
    }
}

/// Lock-free 32-band audio spectrum shared between the audio mixer thread and FFI.
pub struct SpectrumState {
    bands: [AtomicU32; SPECTRUM_BANDS],
    last_read_ms: AtomicU64,
}

impl SpectrumState {
    pub fn new() -> Self {
        Self {
            bands: std::array::from_fn(|_| AtomicU32::new(0.0f32.to_bits())),
            last_read_ms: AtomicU64::new(0),
        }
    }

    pub fn clear(&self) {
        for slot in &self.bands {
            slot.store(0.0f32.to_bits(), Ordering::Relaxed);
        }
    }

    #[inline]
    pub fn is_active(&self) -> bool {
        let last = self.last_read_ms.load(Ordering::Relaxed);
        last != 0 && monotonic_ms().saturating_sub(last) <= SPECTRUM_ACTIVE_TTL_MS
    }

    pub fn snapshot(&self, out: &mut [f32]) -> usize {
        self.last_read_ms.store(monotonic_ms().max(1), Ordering::Relaxed);
        let count = out.len().min(SPECTRUM_BANDS);
        for (dst, slot) in out.iter_mut().take(count).zip(self.bands.iter()) {
            *dst = f32::from_bits(slot.load(Ordering::Relaxed));
        }
        count
    }

    fn push_window(&self, mono: &[f32; FFT_SIZE]) {
        let hann = hann_window();
        let mut re = [0.0f32; FFT_SIZE];
        let mut im = [0.0f32; FFT_SIZE];
        for i in 0..FFT_SIZE {
            re[i] = mono[i] * hann[i];
        }
        fft_in_place(&mut re, &mut im);

        let ranges = band_ranges();
        for (band_idx, slot) in self.bands.iter().enumerate() {
            let (lo, hi, scale) = ranges[band_idx];
            let mut peak_sq = 0.0f32;
            for bin in lo..hi {
                let mag_sq = re[bin] * re[bin] + im[bin] * im[bin];
                if mag_sq > peak_sq {
                    peak_sq = mag_sq;
                }
            }
            let normalized = (peak_sq.sqrt() * scale).ln_1p() / 2.2;
            let target = normalized.clamp(0.0, 1.0);
            let prev = f32::from_bits(slot.load(Ordering::Relaxed));
            let alpha = if target >= prev { 0.68 } else { 0.24 };
            let smoothed = (prev + (target - prev) * alpha).clamp(0.0, 1.0);
            slot.store(smoothed.to_bits(), Ordering::Relaxed);
        }
    }
}

/// In-place radix-2 Cooley-Tukey FFT over `FFT_SIZE` samples using precomputed stage twiddles.
fn fft_in_place(re: &mut [f32; FFT_SIZE], im: &mut [f32; FFT_SIZE]) {
    let mut j = 0usize;
    for i in 1..FFT_SIZE {
        let mut bit = FFT_SIZE >> 1;
        while (j & bit) != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let twiddles = fft_stage_twiddles();
    let mut stage = 0usize;
    let mut len = 2usize;
    while len <= FFT_SIZE {
        let half = len >> 1;
        let (w_sin, w_cos) = twiddles[stage];
        let mut start = 0usize;
        while start < FFT_SIZE {
            let mut wr = 1.0f32;
            let mut wi = 0.0f32;
            for k in 0..half {
                let u_re = re[start + k];
                let u_im = im[start + k];
                let v_re = re[start + k + half] * wr - im[start + k + half] * wi;
                let v_im = re[start + k + half] * wi + im[start + k + half] * wr;
                re[start + k] = u_re + v_re;
                im[start + k] = u_im + v_im;
                re[start + k + half] = u_re - v_re;
                im[start + k + half] = u_im - v_im;
                let next_wr = wr * w_cos - wi * w_sin;
                wi = wr * w_sin + wi * w_cos;
                wr = next_wr;
            }
            start += len;
        }
        len <<= 1;
        stage += 1;
    }
}

const MAX_AUDIO_BYTES: u64 = 1024 * 1024 * 1024;
// Keep only short clips (< ~11.8s stereo 44.1 kHz f32) decoded in RAM.
// Ordinary songs stream directly from the disk-backed decoder instead of
// retaining 16+ MiB of PCM in memory.
const MAX_PCM_SAMPLES: usize = 2 * 1024 * 1024 / size_of::<f32>();
/// Fallback initial sample capacity (256 KiB) when container duration is unknown.
const INITIAL_PCM_FALLBACK_SAMPLES: f64 = 65_536.0;
/// One initial attempt plus three retries for transient network failures.
pub const MAX_LOAD_ATTEMPTS: u32 = 4;
const FIRST_RETRY_DELAY: Duration = Duration::from_millis(400);
const MAX_RETRY_DELAY: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FailureKind {
    /// A newer load replaced this one; nothing is reported to the user.
    Cancelled,
    /// Transport failure or a broken body read. Retried with backoff.
    Network,
    /// The source exists but cannot be used: 4xx/5xx, empty body, wrong scheme.
    Source,
    /// Bytes arrived but do not decode as audio.
    Decode,
    /// Local file or cache write failure.
    Storage,
}

#[derive(Clone, Debug)]
pub struct AudioFailure {
    pub kind: FailureKind,
    message: String,
}

impl AudioFailure {
    fn new(kind: FailureKind, message: impl Into<String>) -> Self {
        Self {
            kind,
            message: message.into(),
        }
    }
    fn cancelled() -> Self {
        Self::new(FailureKind::Cancelled, "Скасовано")
    }
    fn network(message: impl Into<String>) -> Self {
        Self::new(FailureKind::Network, message)
    }
    fn source(message: impl Into<String>) -> Self {
        Self::new(FailureKind::Source, message)
    }
    fn decode(message: impl Into<String>) -> Self {
        Self::new(FailureKind::Decode, message)
    }
    fn storage(message: impl Into<String>) -> Self {
        Self::new(FailureKind::Storage, message)
    }
    pub fn retryable(&self) -> bool {
        matches!(self.kind, FailureKind::Network)
    }
    pub fn is_cancelled(&self) -> bool {
        matches!(self.kind, FailureKind::Cancelled)
    }
    fn into_message(self) -> String {
        self.message
    }
}

/// Backoff between load attempts: 400 ms, 800 ms, 1.6 s, capped at 5 s.
pub fn retry_delay(attempt: u32) -> Duration {
    let factor = 1u32 << attempt.min(16);
    FIRST_RETRY_DELAY
        .saturating_mul(factor)
        .min(MAX_RETRY_DELAY)
}

/// Sleeps before the next attempt, abandoning the wait when a newer load starts.
fn wait_for_retry(attempt: u32, generation: &AtomicU64, expected: u64) -> bool {
    let deadline = Instant::now() + retry_delay(attempt);
    loop {
        if generation.load(Ordering::Acquire) != expected {
            return false;
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return true;
        }
        std::thread::sleep(remaining.min(Duration::from_millis(50)));
    }
}

/// Stable cache name for a remote source. Local files bypass the cache.
fn audio_cache_path(cache_dir: &Path, source: &str) -> PathBuf {
    cache_dir.join(format!("{:x}.audio", Sha256::digest(source.as_bytes())))
}

/// A truncated or corrupt download is re-fetched once its cache file is dropped.
/// Returns true when the file was removed, which makes another attempt useful.
fn discard_undecodable(failure: &AudioFailure, source: &str, cache_dir: &Path) -> bool {
    if failure.kind != FailureKind::Decode {
        return false;
    }
    if source.starts_with("https://") {
        return fs::remove_file(audio_cache_path(cache_dir, source)).is_ok();
    }
    if let Some(payload) = source.strip_prefix(STREAM_PREFIX) {
        if let Ok(spec) = serde_json::from_str::<Value>(payload) {
            let key = spec["cache_key"]
                .as_str()
                .or_else(|| spec["url"].as_str())
                .unwrap_or("");
            if !key.is_empty() {
                return fs::remove_file(audio_cache_path(cache_dir, key)).is_ok();
            }
        }
        return false;
    }
    let path = Path::new(source);
    let in_provider_cache = path
        .parent()
        .and_then(Path::file_name)
        .and_then(|n| n.to_str())
        .is_some_and(|dir| dir.eq_ignore_ascii_case("provider-audio"));
    if in_provider_cache {
        return fs::remove_file(path).is_ok();
    }
    false
}

/// Checks if the file header is clearly non-audio text (e.g. an M3U8 playlist or HTML error page).
fn looks_like_text_playlist_or_html(header: &[u8]) -> bool {
    let trimmed = header
        .iter()
        .skip_while(|b| b.is_ascii_whitespace())
        .copied()
        .take(16)
        .collect::<Vec<_>>();
    trimmed.starts_with(b"#EXTM3U")
        || trimmed.starts_with(b"<!DOCTYPE")
        || trimmed.starts_with(b"<!doctype")
        || trimmed.starts_with(b"<html")
        || trimmed.starts_with(b"<HTML")
}

/// Rebuilds a minimal spec-compliant RIFF/WAVE container (`fmt `, optional `fact`, `data`)
/// when a WAV file has corrupt metadata chunks (e.g. `LIST` subchunk length exceeding parent).
fn sanitize_wav_riff(file: &mut File) -> Option<Vec<u8>> {
    const MAX_SANITIZE_WAV_BYTES: u64 = 256 * 1024 * 1024;
    let len = file.metadata().ok()?.len();
    if !(44..=MAX_SANITIZE_WAV_BYTES).contains(&len) {
        return None;
    }
    file.seek(SeekFrom::Start(0)).ok()?;
    let mut raw = Vec::with_capacity(len as usize);
    file.read_to_end(&mut raw).ok()?;
    if raw.len() < 44 || &raw[0..4] != b"RIFF" || &raw[8..12] != b"WAVE" {
        return None;
    }

    let mut fmt_chunk: Option<&[u8]> = None;
    let mut fact_chunk: Option<&[u8]> = None;
    let mut data_chunk: Option<&[u8]> = None;

    // First pass: walk top-level chunks while skipping metadata chunks such as LIST/INFO.
    let mut pos = 12usize;
    while pos + 8 <= raw.len() {
        let id = &raw[pos..pos + 4];
        let size = u32::from_le_bytes(raw[pos + 4..pos + 8].try_into().ok()?) as usize;
        let body_start = pos + 8;
        let body_end = body_start.saturating_add(size).min(raw.len());
        match id {
            b"fmt " if size >= 16 && body_start + size <= raw.len() => {
                fmt_chunk = Some(&raw[body_start..body_start + size]);
            }
            b"fact" if size >= 4 && body_start + size <= raw.len() => {
                fact_chunk = Some(&raw[body_start..body_start + size]);
            }
            b"data" if body_end > body_start => {
                data_chunk = Some(&raw[body_start..body_end]);
                break;
            }
            _ => {}
        }
        let padded = size.saturating_add(size & 1);
        let next = body_start.saturating_add(padded);
        if next <= pos || next > raw.len() {
            break;
        }
        pos = next;
    }

    // Fallback scan if a corrupt chunk size derailed the walker before reaching `fmt ` or `data`.
    if fmt_chunk.is_none() {
        if let Some(idx) = raw[12..].windows(4).position(|w| w == b"fmt ") {
            let start = 12 + idx;
            if start + 8 <= raw.len() {
                let size = u32::from_le_bytes(raw[start + 4..start + 8].try_into().ok()?) as usize;
                if size >= 16 && start + 8 + size <= raw.len() {
                    fmt_chunk = Some(&raw[start + 8..start + 8 + size]);
                }
            }
        }
    }
    if data_chunk.is_none() {
        if let Some(idx) = raw[12..].windows(4).position(|w| w == b"data") {
            let start = 12 + idx;
            if start + 8 <= raw.len() {
                let size = u32::from_le_bytes(raw[start + 4..start + 8].try_into().ok()?) as usize;
                let body_start = start + 8;
                let body_end = if size > 0 {
                    body_start.saturating_add(size).min(raw.len())
                } else {
                    raw.len()
                };
                if body_end > body_start {
                    data_chunk = Some(&raw[body_start..body_end]);
                }
            }
        }
    }

    let (fmt_bytes, data_bytes) = (fmt_chunk?, data_chunk?);
    let fmt_pad = fmt_bytes.len() & 1;
    let fact_total = fact_chunk.map_or(0, |f| 8 + f.len() + (f.len() & 1));
    let data_pad = data_bytes.len() & 1;
    let riff_payload_len = 4 + (8 + fmt_bytes.len() + fmt_pad) + fact_total + (8 + data_bytes.len() + data_pad);
    let riff_size = u32::try_from(riff_payload_len).ok()?;

    let mut clean = Vec::with_capacity(8 + riff_payload_len);
    clean.extend_from_slice(b"RIFF");
    clean.extend_from_slice(&riff_size.to_le_bytes());
    clean.extend_from_slice(b"WAVE");
    clean.extend_from_slice(b"fmt ");
    clean.extend_from_slice(&(fmt_bytes.len() as u32).to_le_bytes());
    clean.extend_from_slice(fmt_bytes);
    if fmt_pad == 1 {
        clean.push(0);
    }
    if let Some(fact) = fact_chunk {
        clean.extend_from_slice(b"fact");
        clean.extend_from_slice(&(fact.len() as u32).to_le_bytes());
        clean.extend_from_slice(fact);
        if fact.len() & 1 == 1 {
            clean.push(0);
        }
    }
    clean.extend_from_slice(b"data");
    clean.extend_from_slice(&(data_bytes.len() as u32).to_le_bytes());
    clean.extend_from_slice(data_bytes);
    if data_pad == 1 {
        clean.push(0);
    }
    Some(clean)
}

struct PreparedAudio {
    source: Box<dyn Source<Item = f32> + Send>,
    duration: Option<Duration>,
    gain: Option<f32>,
}

fn decode_ahead(
    mut file: File,
    generation: &AtomicU64,
    expected: u64,
) -> Result<PreparedAudio, AudioFailure> {
    let mut head = [0u8; 32];
    let head_len = file.read(&mut head).unwrap_or(0);
    file.seek(SeekFrom::Start(0))
        .map_err(|e| AudioFailure::storage(format!("Не вдалося відкрити аудіо: {e}")))?;
    if head_len >= 7 && looks_like_text_playlist_or_html(&head[..head_len]) {
        return Err(AudioFailure::decode(
            "Аудіоджерело повернуло плейлист або сторінку замість аудіофайлу",
        ));
    }
    let backup = file
        .try_clone()
        .map_err(|e| AudioFailure::storage(format!("Не вдалося відкрити аудіо: {e}")))?;
    match Decoder::try_from(backup) {
        Ok(decoder) => decode_stream(decoder, file, generation, expected),
        Err(first_err) => {
            let is_riff_wav = head_len >= 12 && &head[0..4] == b"RIFF" && &head[8..12] == b"WAVE";
            if is_riff_wav {
                if let Some(clean) = sanitize_wav_riff(&mut file) {
                    if let Ok(mut temp) = tempfile::tempfile() {
                        if temp.write_all(&clean).is_ok() && temp.seek(SeekFrom::Start(0)).is_ok() {
                            if let Ok(backup) = temp.try_clone() {
                                if let Ok(decoder) = Decoder::try_from(backup) {
                                    return decode_stream(decoder, temp, generation, expected);
                                }
                            }
                        }
                    }
                }
            }
            Err(AudioFailure::decode(format!(
                "Не вдалося відкрити аудіо: {first_err}"
            )))
        }
    }
}

fn decode_stream<S>(
    mut decoder: S,
    mut reopen: File,
    generation: &AtomicU64,
    expected: u64,
) -> Result<PreparedAudio, AudioFailure>
where
    S: Source<Item = f32> + Send + 'static,
{
    let channels = decoder.channels();
    let rate = decoder.sample_rate();
    let duration = decoder.total_duration();
    let estimate = duration.map(|d| d.as_secs_f64() * channels as f64 * rate as f64);
    if estimate.is_some_and(|n| n > MAX_PCM_SAMPLES as f64) {
        return Ok(PreparedAudio {
            source: Box::new(decoder),
            duration,
            gain: None,
        });
    }
    let mut samples = Vec::with_capacity(
        estimate
            .unwrap_or(INITIAL_PCM_FALLBACK_SAMPLES)
            .clamp(0.0, MAX_PCM_SAMPLES as f64) as usize,
    );
    let mut energy = 0.0f64;
    while let Some(sample) = decoder.next() {
        if samples.len() % 16384 == 0 && generation.load(Ordering::Acquire) != expected {
            return Err(AudioFailure::cancelled());
        }
        if samples.len() == MAX_PCM_SAMPLES {
            drop(decoder);
            drop(samples);
            reopen
                .seek(SeekFrom::Start(0))
                .map_err(|e| AudioFailure::storage(e.to_string()))?;
            let decoder =
                Decoder::try_from(reopen).map_err(|e| AudioFailure::decode(e.to_string()))?;
            return Ok(PreparedAudio {
                source: Box::new(decoder),
                duration,
                gain: None,
            });
        }
        if samples.len() == samples.capacity() {
            let wanted = (samples.capacity().max(1) * 2).min(MAX_PCM_SAMPLES);
            samples.reserve_exact(wanted - samples.len());
        }
        energy += (sample as f64) * (sample as f64);
        samples.push(sample);
    }
    if samples.is_empty() {
        return Err(AudioFailure::source("Аудіоджерело не містить звуку"));
    }
    let duration = Duration::from_secs_f64(samples.len() as f64 / channels as f64 / rate as f64);
    let rms = (energy / samples.len() as f64).sqrt().max(1e-5);
    let gain = (0.16 / rms).clamp(0.1, 1.0) as f32;
    Ok(PreparedAudio {
        source: Box::new(rodio::buffer::SamplesBuffer::new(channels, rate, samples)),
        duration: Some(duration),
        gain: Some(gain),
    })
}

#[derive(Clone, Debug, PartialEq)]
pub struct PlayerState {
    pub track: Option<Value>,
    pub playing: bool,
    pub loading: bool,
    pub position: f64,
    pub duration: f64,
    pub volume: f32,
    /// Short user-facing note while the loader retries a transient failure.
    pub status: String,
    pub loop_a: Option<f64>,
    pub loop_b: Option<f64>,
}
impl Default for PlayerState {
    fn default() -> Self {
        Self {
            track: None,
            playing: false,
            loading: false,
            position: 0.0,
            duration: 0.0,
            volume: 0.8,
            status: String::new(),
            loop_a: None,
            loop_b: None,
        }
    }
}

#[derive(Clone, Debug)]
pub struct ListeningReport {
    pub track: Value,
    pub user_id: String,
    pub session_id: String,
    pub started_at: f64,
    pub heard_seconds: f64,
    pub history_due: bool,
}

#[derive(Clone, Debug)]
pub enum AudioEvent {
    State(PlayerState),
    Finished,
    Error(String),
    Listening {
        track: Value,
        user_id: String,
        session_id: String,
        started_at: f64,
        heard_seconds: f64,
        history_due: bool,
    },
}

enum Command {
    Load {
        generation: u64,
        track: Value,
        source: String,
        start: f64,
        limit: Option<f64>,
    },
    Ready {
        generation: u64,
        audio: Result<PreparedAudio, AudioFailure>,
    },
    /// Emitted by the cache worker before it starts another attempt.
    Retrying {
        generation: u64,
        attempt: u32,
        total: u32,
    },
    Play,
    Pause,
    Toggle,
    Seek(f64),
    Volume(f32),
    Speed(f32),
    Normalize(bool),
    SetLoop {
        start: Option<f64>,
        end: Option<f64>,
    },
    Identity(String),
    Stop,
    Drain(Sender<Option<ListeningReport>>),
    Shutdown,
}
struct LoadRequest {
    generation: u64,
    source: String,
}

#[derive(Clone)]
pub struct AudioPlayer {
    commands: Sender<Command>,
    generation: Arc<AtomicU64>,
    speed: Arc<AtomicU32>,
    normalize: Arc<AtomicBool>,
    spectrum: Arc<SpectrumState>,
    dsp: Arc<DspParams>,
}
impl AudioPlayer {
    pub fn new() -> (Self, Receiver<AudioEvent>) {
        Self::new_in(std::env::temp_dir().join("SoundFlow-native-audio"))
    }
    pub fn new_in(cache_dir: PathBuf) -> (Self, Receiver<AudioEvent>) {
        let (commands, input) = mpsc::channel();
        let (events, output) = mpsc::channel();
        let (loads, pending) = mpsc::channel::<LoadRequest>();
        let generation = Arc::new(AtomicU64::new(0));
        let speed = Arc::new(AtomicU32::new(1.0f32.to_bits()));
        let normalize = Arc::new(AtomicBool::new(true));
        let spectrum = Arc::new(SpectrumState::new());
        let dsp = Arc::new(DspParams::new());
        let speed_handle = speed.clone();
        let normalize_handle = normalize.clone();
        let spectrum_handle = spectrum.clone();
        let dsp_handle = dsp.clone();
        let loader_commands = commands.clone();
        let loader_generation = generation.clone();
        std::thread::Builder::new()
            .name("soundflow-audio-cache".into())
            .spawn(move || {
                while let Ok(mut request) = pending.recv() {
                    while let Ok(newer) = pending.try_recv() {
                        request = newer;
                    }
                    if loader_generation.load(Ordering::Acquire) != request.generation {
                        continue;
                    }
                    let mut attempt = 1;
                    let audio = loop {
                        let prepared = prepare_source(
                            &request.source,
                            &cache_dir,
                            &loader_generation,
                            request.generation,
                        );
                        match prepared {
                            Ok(audio) => break Ok(audio),
                            Err(failure) => {
                                // A corrupt or truncated cache entry is dropped even on
                                // the final attempt, so the next play re-downloads it.
                                let cleared =
                                    discard_undecodable(&failure, &request.source, &cache_dir);
                                let retry = attempt < MAX_LOAD_ATTEMPTS
                                    && (failure.retryable() || cleared);
                                if !retry {
                                    break Err(failure);
                                }
                                let _ = loader_commands.send(Command::Retrying {
                                    generation: request.generation,
                                    attempt: attempt + 1,
                                    total: MAX_LOAD_ATTEMPTS,
                                });
                                if !wait_for_retry(
                                    attempt.saturating_sub(1),
                                    &loader_generation,
                                    request.generation,
                                ) {
                                    break Err(AudioFailure::cancelled());
                                }
                                attempt += 1;
                            }
                        }
                    };
                    let _ = loader_commands.send(Command::Ready {
                        generation: request.generation,
                        audio,
                    });
                }
            })
            .expect("Start native audio cache worker");
        let actor_generation = generation.clone();
        std::thread::Builder::new()
            .name("soundflow-audio".into())
            .spawn(move || {
                audio_loop(
                    input,
                    events,
                    loads,
                    actor_generation,
                    speed_handle.clone(),
                    normalize_handle.clone(),
                    spectrum_handle,
                    dsp_handle,
                );
            })
            .expect("Start native audio worker");
        (
            Self {
                commands,
                generation,
                speed,
                normalize,
                spectrum,
                dsp,
            },
            output,
        )
    }
    pub fn set_dsp(
        &self,
        bass_db: f32,
        treble_db: f32,
        reverb_mix: f32,
        spatial_width: f32,
        trim_silence: bool,
    ) {
        self.dsp
            .update(bass_db, treble_db, reverb_mix, spatial_width, trim_silence);
    }
    pub fn set_loop(&self, start: Option<f64>, end: Option<f64>) {
        let start = start.filter(|v| v.is_finite() && *v >= 0.0);
        let end = end.filter(|v| v.is_finite() && *v >= 0.0);
        let _ = self.commands.send(Command::SetLoop { start, end });
    }
    pub fn spectrum_snapshot(&self, out: &mut [f32]) -> usize {
        self.spectrum.snapshot(out)
    }
    pub fn load(&self, track: Value, source: String, start: f64, limit: Option<f64>) {
        let generation = self.generation.fetch_add(1, Ordering::AcqRel) + 1;
        let start = if start.is_finite() {
            start.max(0.0)
        } else {
            0.0
        };
        let limit = limit.filter(|value| value.is_finite() && *value > 0.0);
        let _ = self.commands.send(Command::Load {
            generation,
            track,
            source,
            start,
            limit,
        });
    }
    pub fn play(&self) {
        let _ = self.commands.send(Command::Play);
    }
    pub fn pause(&self) {
        let _ = self.commands.send(Command::Pause);
    }
    pub fn toggle(&self) {
        let _ = self.commands.send(Command::Toggle);
    }
    pub fn seek(&self, position: f64) {
        if position.is_finite() {
            let _ = self.commands.send(Command::Seek(position.max(0.0)));
        }
    }
    pub fn set_volume(&self, volume: f32) {
        if volume.is_finite() {
            let _ = self.commands.send(Command::Volume(volume.clamp(0.0, 1.0)));
        }
    }
    pub fn set_speed(&self, speed: f32) {
        let speed = speed.clamp(0.5, 2.0);
        self.speed.store(speed.to_bits(), Ordering::Relaxed);
        let _ = self.commands.send(Command::Speed(speed));
    }
    pub fn set_normalize(&self, enabled: bool) {
        self.normalize.store(enabled, Ordering::Relaxed);
        let _ = self.commands.send(Command::Normalize(enabled));
    }
    pub fn set_identity(&self, user_id: String) {
        let _ = self.commands.send(Command::Identity(user_id));
    }
    pub fn stop(&self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
        let _ = self.commands.send(Command::Stop);
    }
    pub fn drain(&self) -> Option<ListeningReport> {
        let (sender, receiver) = mpsc::channel();
        self.commands.send(Command::Drain(sender)).ok()?;
        receiver.recv_timeout(Duration::from_secs(2)).ok().flatten()
    }
    pub fn shutdown(&self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
        let _ = self.commands.send(Command::Shutdown);
    }
}

// PCM gain is measured in the loader; long streams retain a bounded rolling envelope.
// Also runs optional zero-allocation real-time DSP (biquad bass/treble, M/S spatial,
// lazy stereo reverb, soft-clipper, intro silence trim) and feeds the lock-free 32-band FFT.
struct NormalizedSource<S> {
    inner: S,
    enabled: Arc<AtomicBool>,
    fixed_gain: Option<f32>,
    rms: f32,
    gain: f32,
    rms_counter: u8,
    spectrum: Arc<SpectrumState>,
    dsp: Arc<DspParams>,
    dsp_rev: u32,
    dsp_active: bool,
    eq_active: bool,
    reverb_mix: f32,
    spatial_width: f32,
    bass_coeffs: BiquadCoeffs,
    treble_coeffs: BiquadCoeffs,
    bass_state: [BiquadState; 2],
    treble_state: [BiquadState; 2],
    reverb: Option<Box<StereoReverb>>,
    pending_right: Option<f32>,
    leading_trim_frames: usize,
    sample_rate: u32,
    channels: usize,
    inv_channels: f32,
    channel_acc: f32,
    channel_idx: usize,
    fft_buf: [f32; FFT_SIZE],
    fft_pos: usize,
    fft_skip: u8,
}

impl<S: Source<Item = f32>> NormalizedSource<S> {
    fn new(
        inner: S,
        enabled: Arc<AtomicBool>,
        fixed_gain: Option<f32>,
        spectrum: Arc<SpectrumState>,
        dsp: Arc<DspParams>,
        trim_intro: bool,
    ) -> Self {
        let channels = (inner.channels() as usize).max(1);
        let sample_rate = inner.sample_rate().max(8_000);
        let trim_frames = if trim_intro && dsp.trim_silence() {
            // Trim up to 8 seconds of dead digital silence at track start (YouTube intros).
            (sample_rate as usize).saturating_mul(8)
        } else {
            0
        };
        let mut me = Self {
            inner,
            enabled,
            fixed_gain,
            rms: 0.02,
            gain: 1.0,
            rms_counter: 0,
            spectrum,
            dsp,
            dsp_rev: 0,
            dsp_active: false,
            eq_active: false,
            reverb_mix: 0.0,
            spatial_width: 1.0,
            bass_coeffs: BiquadCoeffs::BYPASS,
            treble_coeffs: BiquadCoeffs::BYPASS,
            bass_state: [BiquadState::default(); 2],
            treble_state: [BiquadState::default(); 2],
            reverb: None,
            pending_right: None,
            leading_trim_frames: trim_frames,
            sample_rate,
            channels,
            inv_channels: 1.0 / channels as f32,
            channel_acc: 0.0,
            channel_idx: 0,
            fft_buf: [0.0; FFT_SIZE],
            fft_pos: 0,
            fft_skip: 0,
        };
        me.sync_dsp();
        me
    }

    #[inline]
    fn sync_dsp(&mut self) {
        let (rev, bass_db, treble_db, reverb_mix, spatial_width) = self.dsp.snapshot();
        if rev == self.dsp_rev {
            return;
        }
        self.dsp_rev = rev;
        let sr = self.sample_rate as f32;
        self.bass_coeffs = BiquadCoeffs::low_shelf(sr, 110.0, bass_db);
        self.treble_coeffs = BiquadCoeffs::high_shelf(sr, 8_500.0, treble_db);
        self.eq_active = bass_db.abs() >= 0.05 || treble_db.abs() >= 0.05;
        self.reverb_mix = reverb_mix;
        self.spatial_width = spatial_width;
        if reverb_mix > 0.001 && self.reverb.is_none() {
            self.reverb = Some(Box::new(StereoReverb::new(self.sample_rate)));
        } else if reverb_mix <= 0.001 && self.reverb.is_some() {
            // Release reverb delay buffers when turned off to keep RAM lean.
            self.reverb = None;
        }
        self.dsp_active =
            self.eq_active || reverb_mix > 0.001 || (spatial_width - 1.0).abs() > 0.01;
    }

    #[inline]
    fn normalize_sample(&mut self, sample: f32) -> f32 {
        if !self.enabled.load(Ordering::Relaxed) {
            sample
        } else if let Some(gain) = self.fixed_gain {
            sample * gain
        } else {
            self.rms = self.rms * 0.9992 + sample * sample * 0.0008;
            self.rms_counter = self.rms_counter.wrapping_add(1);
            if self.rms_counter >= RMS_DECIMATE_SAMPLES {
                self.rms_counter = 0;
                let rms = self.rms.sqrt().max(1e-5);
                let target = (0.16 / rms).clamp(0.1, 1.0);
                self.gain += (target - self.gain) * 0.05;
            }
            (sample * self.gain).clamp(-1.0, 1.0)
        }
    }

    #[inline]
    fn feed_fft(&mut self, mono: f32) {
        if self.fft_skip == 0 {
            self.fft_buf[self.fft_pos] = mono;
            self.fft_pos += 1;
            if self.fft_pos >= FFT_SIZE {
                self.fft_pos = 0;
                if self.spectrum.is_active() {
                    self.spectrum.push_window(&self.fft_buf);
                }
                self.fft_skip = FFT_WINDOW_STRIDE - 1;
            }
        } else {
            self.fft_pos += 1;
            if self.fft_pos >= FFT_SIZE {
                self.fft_pos = 0;
                self.fft_skip -= 1;
            }
        }
    }
}

impl<S: Source<Item = f32>> Iterator for NormalizedSource<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if let Some(right) = self.pending_right.take() {
            return Some(right);
        }

        // Pull next sample, optionally trimming dead leading silence on full-frame boundaries.
        let mut first = self.inner.next()?;
        if self.leading_trim_frames > 0 && self.channel_idx == 0 {
            const SILENCE_THRESH: f32 = 0.0015;
            if self.channels == 2 {
                let mut second = self.inner.next().unwrap_or(0.0);
                while self.leading_trim_frames > 0
                    && first.abs() < SILENCE_THRESH
                    && second.abs() < SILENCE_THRESH
                {
                    self.leading_trim_frames -= 1;
                    let Some(next_l) = self.inner.next() else {
                        self.leading_trim_frames = 0;
                        return None;
                    };
                    first = next_l;
                    second = self.inner.next().unwrap_or(0.0);
                }
                self.leading_trim_frames = 0;
                self.sync_dsp();
                let mut l = self.normalize_sample(first);
                let mut r = self.normalize_sample(second);
                if self.dsp_active {
                    if self.eq_active {
                        l = self.bass_state[0].process(l, &self.bass_coeffs);
                        l = self.treble_state[0].process(l, &self.treble_coeffs);
                        r = self.bass_state[1].process(r, &self.bass_coeffs);
                        r = self.treble_state[1].process(r, &self.treble_coeffs);
                    }
                    if (self.spatial_width - 1.0).abs() > 0.01 {
                        let mid = 0.5 * (l + r);
                        let side = 0.5 * (l - r) * self.spatial_width;
                        l = mid + side;
                        r = mid - side;
                    }
                    if let Some(rev) = self.reverb.as_mut() {
                        (l, r) = rev.process_stereo(l, r, self.reverb_mix);
                    }
                    l = soft_clip(l);
                    r = soft_clip(r);
                }
                self.feed_fft(0.5 * (l + r));
                self.pending_right = Some(r);
                return Some(l);
            } else {
                while self.leading_trim_frames > 0 && first.abs() < SILENCE_THRESH {
                    self.leading_trim_frames -= 1;
                    for _ in 1..self.channels {
                        let _ = self.inner.next();
                    }
                    first = self.inner.next()?;
                }
                self.leading_trim_frames = 0;
            }
        }

        if self.channel_idx == 0 {
            self.sync_dsp();
        }

        // Fast stereo coupled path when DSP is active (EQ + M/S spatial + stereo reverb).
        if self.channels == 2 && self.channel_idx == 0 && self.dsp_active {
            let second = self.inner.next().unwrap_or(0.0);
            let mut l = self.normalize_sample(first);
            let mut r = self.normalize_sample(second);
            if self.eq_active {
                l = self.bass_state[0].process(l, &self.bass_coeffs);
                l = self.treble_state[0].process(l, &self.treble_coeffs);
                r = self.bass_state[1].process(r, &self.bass_coeffs);
                r = self.treble_state[1].process(r, &self.treble_coeffs);
            }
            if (self.spatial_width - 1.0).abs() > 0.01 {
                let mid = 0.5 * (l + r);
                let side = 0.5 * (l - r) * self.spatial_width;
                l = mid + side;
                r = mid - side;
            }
            if let Some(rev) = self.reverb.as_mut() {
                (l, r) = rev.process_stereo(l, r, self.reverb_mix);
            }
            l = soft_clip(l);
            r = soft_clip(r);
            self.feed_fft(0.5 * (l + r));
            self.pending_right = Some(r);
            return Some(l);
        }

        let mut out = self.normalize_sample(first);
        if self.dsp_active {
            let ch = self.channel_idx.min(1);
            if self.eq_active {
                out = self.bass_state[ch].process(out, &self.bass_coeffs);
                out = self.treble_state[ch].process(out, &self.treble_coeffs);
            }
            if let Some(rev) = self.reverb.as_mut() {
                let (wl, _) = rev.process_stereo(out, out, self.reverb_mix);
                out = wl;
            }
            out = soft_clip(out);
        }
        self.channel_acc += out;
        self.channel_idx += 1;
        if self.channel_idx >= self.channels {
            let mono = self.channel_acc * self.inv_channels;
            self.channel_acc = 0.0;
            self.channel_idx = 0;
            self.feed_fft(mono);
        }
        Some(out)
    }
}

impl<S: Source<Item = f32>> Source for NormalizedSource<S> {
    fn current_span_len(&self) -> Option<usize> {
        self.inner.current_span_len()
    }
    fn channels(&self) -> rodio::ChannelCount {
        self.inner.channels()
    }
    fn sample_rate(&self) -> rodio::SampleRate {
        self.inner.sample_rate()
    }
    fn total_duration(&self) -> Option<Duration> {
        self.inner.total_duration()
    }
    fn try_seek(&mut self, position: Duration) -> Result<(), rodio::source::SeekError> {
        self.inner.try_seek(position)?;
        self.rms = 0.02;
        self.gain = 1.0;
        self.pending_right = None;
        self.channel_acc = 0.0;
        self.channel_idx = 0;
        self.leading_trim_frames = 0;
        self.bass_state[0].reset();
        self.bass_state[1].reset();
        self.treble_state[0].reset();
        self.treble_state[1].reset();
        if let Some(rev) = self.reverb.as_mut() {
            rev.clear();
        }
        Ok(())
    }
}

struct ProgressiveState {
    written: u64,
    total: Option<u64>,
    finished: bool,
    cancelled: bool,
    error: Option<String>,
}

struct ProgressiveShared {
    state: Mutex<ProgressiveState>,
    cv: Condvar,
    partial_path: PathBuf,
    complete_path: PathBuf,
    cache_dir: PathBuf,
}

struct ProgressiveReader {
    file: Option<File>,
    pos: u64,
    shared: Arc<ProgressiveShared>,
    generation: Arc<AtomicU64>,
    expected: u64,
}

impl Drop for ProgressiveReader {
    fn drop(&mut self) {
        // Close our read handle first so Windows permits promoting `.partial` -> `.audio`.
        self.file.take();
        let finished = self
            .shared
            .state
            .lock()
            .map(|s| s.finished && s.error.is_none() && !s.cancelled)
            .unwrap_or(false);
        if finished && !self.shared.complete_path.is_file() {
            if fs::rename(&self.shared.partial_path, &self.shared.complete_path).is_ok() {
                prune_audio_cache(&self.shared.cache_dir, &self.shared.complete_path);
            }
        }
    }
}

impl Read for ProgressiveReader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        let mut guard = self
            .shared
            .state
            .lock()
            .map_err(|_| io::Error::other("progressive lock poisoned"))?;
        loop {
            if self.generation.load(Ordering::Acquire) != self.expected {
                guard.cancelled = true;
                return Err(io::Error::new(io::ErrorKind::Interrupted, "cancelled"));
            }
            if self.pos < guard.written {
                let available = (guard.written - self.pos) as usize;
                let wanted = buf.len().min(available);
                drop(guard);
                let file = self
                    .file
                    .as_mut()
                    .ok_or_else(|| io::Error::other("progressive reader closed"))?;
                file.seek(SeekFrom::Start(self.pos))?;
                let count = file.read(&mut buf[..wanted])?;
                self.pos += count as u64;
                return Ok(count);
            }
            if let Some(error) = &guard.error {
                return Err(io::Error::other(error.clone()));
            }
            if guard.finished {
                return Ok(0);
            }
            let (next_guard, _) = self
                .shared
                .cv
                .wait_timeout(guard, Duration::from_millis(80))
                .map_err(|_| io::Error::other("progressive wait poisoned"))?;
            guard = next_guard;
        }
    }
}

impl Seek for ProgressiveReader {
    fn seek(&mut self, style: SeekFrom) -> io::Result<u64> {
        let mut guard = self
            .shared
            .state
            .lock()
            .map_err(|_| io::Error::other("progressive lock poisoned"))?;
        let target: i64 = match style {
            SeekFrom::Start(offset) => offset as i64,
            SeekFrom::Current(delta) => self.pos as i64 + delta,
            SeekFrom::End(delta) => {
                // Wait only if total length isn't known from Content-Length yet.
                while guard.total.is_none() && !guard.finished && guard.error.is_none() {
                    if self.generation.load(Ordering::Acquire) != self.expected {
                        return Err(io::Error::new(io::ErrorKind::Interrupted, "cancelled"));
                    }
                    let (next_guard, _) = self
                        .shared
                        .cv
                        .wait_timeout(guard, Duration::from_millis(80))
                        .map_err(|_| io::Error::other("progressive wait poisoned"))?;
                    guard = next_guard;
                }
                let length = guard.total.unwrap_or(guard.written);
                length as i64 + delta
            }
        };
        if target < 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid seek to negative position",
            ));
        }
        self.pos = target as u64;
        Ok(self.pos)
    }
}

fn prepare_source(
    source: &str,
    cache_dir: &Path,
    generation: &Arc<AtomicU64>,
    expected: u64,
) -> Result<PreparedAudio, AudioFailure> {
    if let Some(payload) = source.strip_prefix(STREAM_PREFIX) {
        return prepare_progressive_stream(payload, cache_dir, generation, expected);
    }
    let file = prepare_audio(source, cache_dir, generation, expected)?;
    decode_ahead(file, generation, expected)
}

fn prepare_progressive_stream(
    payload: &str,
    cache_dir: &Path,
    generation: &Arc<AtomicU64>,
    expected: u64,
) -> Result<PreparedAudio, AudioFailure> {
    let spec: Value = serde_json::from_str(payload)
        .map_err(|_| AudioFailure::source("Недійсні параметри аудіопотоку"))?;
    let url = spec["url"]
        .as_str()
        .filter(|u| u.starts_with("https://"))
        .ok_or_else(|| AudioFailure::source("Недійсна адреса аудіопотоку"))?
        .to_string();
    let cache_key = spec["cache_key"].as_str().unwrap_or(&url);
    let known_size = spec["size"].as_u64().filter(|&s| s > 0 && s <= MAX_AUDIO_BYTES);
    let chunked = spec["chunked"].as_bool().unwrap_or(false);
    let sc_headers = spec["sc_headers"].as_bool().unwrap_or(false);

    fs::create_dir_all(cache_dir)
        .map_err(|_| AudioFailure::storage("Не вдалося створити аудіокеш"))?;
    let complete = audio_cache_path(cache_dir, cache_key);
    if complete.is_file() {
        let file =
            File::open(&complete).map_err(|_| AudioFailure::storage("Аудіокеш недоступний"))?;
        return decode_ahead(file, generation, expected);
    }

    let partial = cache_dir.join(format!(
        "{}.{}.partial",
        complete
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("audio"),
        expected
    ));
    let writer = File::create(&partial)
        .map_err(|_| AudioFailure::storage("Не вдалося зберегти аудіокеш"))?;
    let reader_file = File::open(&partial)
        .map_err(|_| AudioFailure::storage("Не вдалося відкрити аудіокеш"))?;

    let shared = Arc::new(ProgressiveShared {
        state: Mutex::new(ProgressiveState {
            written: 0,
            total: known_size,
            finished: false,
            cancelled: false,
            error: None,
        }),
        cv: Condvar::new(),
        partial_path: partial.clone(),
        complete_path: complete,
        cache_dir: cache_dir.to_path_buf(),
    });

    let dl_shared = shared.clone();
    let dl_gen = generation.clone();
    std::thread::Builder::new()
        .name("soundflow-stream-dl".into())
        .spawn(move || {
            let mut file = writer;
            let outcome: Result<(), String> = (|| {
                let client = reqwest::blocking::Client::builder()
                    .connect_timeout(Duration::from_secs(10))
                    .timeout(Duration::from_secs(60))
                    .redirect(reqwest::redirect::Policy::limited(5))
                    .build()
                    .map_err(|_| "Не вдалося підготувати аудіозапит".to_string())?;
                let mut written = 0u64;
                if chunked {
                    let total = known_size.ok_or_else(|| "Невідомий розмір потоку".to_string())?;
                    let mut offset = 0u64;
                    let mut first = true;
                    while offset < total {
                        if dl_gen.load(Ordering::Acquire) != expected {
                            return Err("cancelled".into());
                        }
                        let step = if first {
                            PROGRESSIVE_START_BYTES
                        } else {
                            PROGRESSIVE_CHUNK_BYTES
                        };
                        first = false;
                        let end = (offset + step - 1).min(total - 1);
                        let mut req = client
                            .get(&url)
                            .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36")
                            .header("Range", format!("bytes={offset}-{end}"));
                        if sc_headers {
                            req = req
                                .header("Origin", "https://soundcloud.com")
                                .header("Referer", "https://soundcloud.com/");
                        }
                        let mut response = req
                            .send()
                            .map_err(|_| "Аудіоджерело не відповідає".to_string())?
                            .error_for_status()
                            .map_err(|e| format!("Аудіоджерело недоступне ({e})"))?;
                        let mut buf = [0u8; 32 * 1024];
                        loop {
                            if dl_gen.load(Ordering::Acquire) != expected {
                                return Err("cancelled".into());
                            }
                            let count = response
                                .read(&mut buf)
                                .map_err(|_| "З’єднання з аудіоджерелом перервано".to_string())?;
                            if count == 0 {
                                break;
                            }
                            file.write_all(&buf[..count])
                                .map_err(|_| "Не вдалося записати аудіокеш".to_string())?;
                            written += count as u64;
                            if let Ok(mut st) = dl_shared.state.lock() {
                                st.written = written;
                                dl_shared.cv.notify_all();
                            }
                        }
                        offset = end + 1;
                    }
                } else {
                    let mut req = client.get(&url).header(
                        "User-Agent",
                        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36",
                    );
                    if sc_headers {
                        req = req
                            .header("Origin", "https://soundcloud.com")
                            .header("Referer", "https://soundcloud.com/");
                    }
                    let mut response = req
                        .send()
                        .map_err(|_| "Аудіоджерело не відповідає".to_string())?
                        .error_for_status()
                        .map_err(|e| format!("Аудіоджерело недоступне ({e})"))?;
                    if let Some(len) = response.content_length().filter(|&s| s > 0 && s <= MAX_AUDIO_BYTES) {
                        if let Ok(mut st) = dl_shared.state.lock() {
                            st.total = Some(len);
                            dl_shared.cv.notify_all();
                        }
                    }
                    let mut buf = [0u8; 32 * 1024];
                    loop {
                        if dl_gen.load(Ordering::Acquire) != expected {
                            return Err("cancelled".into());
                        }
                        let count = response
                            .read(&mut buf)
                            .map_err(|_| "З’єднання з аудіоджерелом перервано".to_string())?;
                        if count == 0 {
                            break;
                        }
                        if written + count as u64 > MAX_AUDIO_BYTES {
                            return Err("Аудіофайл перевищує розмір кешу".into());
                        }
                        file.write_all(&buf[..count])
                            .map_err(|_| "Не вдалося записати аудіокеш".to_string())?;
                        written += count as u64;
                        if let Ok(mut st) = dl_shared.state.lock() {
                            st.written = written;
                            dl_shared.cv.notify_all();
                        }
                    }
                }
                let _ = file.flush();
                Ok(())
            })();
            drop(file);
            let failed = outcome.is_err();
            if let Ok(mut st) = dl_shared.state.lock() {
                match outcome {
                    Ok(()) => {
                        st.total = Some(st.written);
                        st.finished = true;
                    }
                    Err(ref msg) if msg == "cancelled" => {
                        st.cancelled = true;
                        st.finished = true;
                    }
                    Err(msg) => {
                        st.error = Some(msg);
                        st.finished = true;
                    }
                }
                dl_shared.cv.notify_all();
            }
            if failed {
                let _ = fs::remove_file(&dl_shared.partial_path);
            }
        })
        .map_err(|_| AudioFailure::storage("Не вдалося запустити завантаження потоку"))?;

    // Wait only until the first 256 KiB (~10-16s of audio + MP4 moov header) is buffered.
    {
        let mut guard = shared
            .state
            .lock()
            .map_err(|_| AudioFailure::storage("Стан аудіопотоку недоступний"))?;
        while guard.written < PROGRESSIVE_START_BYTES && !guard.finished && guard.error.is_none() {
            if generation.load(Ordering::Acquire) != expected {
                guard.cancelled = true;
                return Err(AudioFailure::cancelled());
            }
            let (next_guard, _) = shared
                .cv
                .wait_timeout(guard, Duration::from_millis(50))
                .map_err(|_| AudioFailure::storage("Стан аудіопотоку недоступний"))?;
            guard = next_guard;
        }
        if let Some(error) = guard.error.clone() {
            return Err(AudioFailure::network(error));
        }
        if guard.cancelled || generation.load(Ordering::Acquire) != expected {
            return Err(AudioFailure::cancelled());
        }
    }

    let reader = ProgressiveReader {
        file: Some(reader_file),
        pos: 0,
        shared,
        generation: generation.clone(),
        expected,
    };
    let decoder = Decoder::try_from(io::BufReader::new(reader))
        .map_err(|e| AudioFailure::decode(format!("Не вдалося відкрити аудіопотік: {e}")))?;
    let duration = decoder.total_duration();
    Ok(PreparedAudio {
        source: Box::new(decoder),
        duration,
        gain: None,
    })
}

fn prepare_audio(
    source: &str,
    cache_dir: &Path,
    generation: &AtomicU64,
    expected: u64,
) -> Result<File, AudioFailure> {
    if generation.load(Ordering::Acquire) != expected {
        return Err(AudioFailure::cancelled());
    }
    if !source.starts_with("https://") {
        if source.contains("://") {
            return Err(AudioFailure::source("Непідтримуване аудіоджерело"));
        }
        return File::open(source)
            .map_err(|_| AudioFailure::source("Не вдалося відкрити локальне аудіо"));
    }
    fs::create_dir_all(cache_dir)
        .map_err(|_| AudioFailure::storage("Не вдалося створити аудіокеш"))?;
    // Single source of truth for the cache name: the retry path drops the same
    // file when it cannot be decoded.
    let complete = audio_cache_path(cache_dir, source);
    if complete.is_file() {
        return File::open(&complete).map_err(|_| AudioFailure::storage("Аудіокеш недоступний"));
    }
    let partial = cache_dir.join(format!(
        "{}.{}.partial",
        complete
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("audio"),
        expected
    ));
    let result = (|| {
        let client = reqwest::blocking::Client::builder()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(60))
            .redirect(reqwest::redirect::Policy::limited(5))
            .build()
            .map_err(|_| AudioFailure::network("Не вдалося підготувати аудіозапит"))?;
        let mut response = client
            .get(source)
            .header("User-Agent", "Mozilla/5.0 SoundFlow/3.2")
            .send()
            .map_err(|error| {
                if error.is_timeout() || error.is_connect() || error.is_request() {
                    AudioFailure::network(
                        "Аудіоджерело не відповідає. Спробуй іншу версію треку.",
                    )
                } else {
                    AudioFailure::source(
                        "Аудіоджерело недоступне. Спробуй іншу версію треку.",
                    )
                }
            })?
            .error_for_status()
            .map_err(|_| {
                AudioFailure::source("Аудіоджерело недоступне. Спробуй іншу версію треку.")
            })?;
        if response.url().scheme() != "https"
            || response
                .content_length()
                .is_some_and(|size| size > MAX_AUDIO_BYTES)
        {
            return Err(AudioFailure::source("Аудіоджерело недоступне або завелике"));
        }
        let mut file = File::create(&partial)
            .map_err(|_| AudioFailure::storage("Не вдалося зберегти аудіокеш"))?;
        let mut buffer = [0u8; 64 * 1024];
        let mut bytes = 0u64;
        loop {
            if generation.load(Ordering::Acquire) != expected {
                return Err(AudioFailure::cancelled());
            }
            let count = response.read(&mut buffer).map_err(|_| {
                AudioFailure::network("З’єднання з аудіоджерелом перервано")
            })?;
            if count == 0 {
                break;
            }
            bytes += count as u64;
            if bytes > MAX_AUDIO_BYTES {
                return Err(AudioFailure::source("Аудіофайл перевищує розмір кешу"));
            }
            file.write_all(&buffer[..count])
                .map_err(|_| AudioFailure::storage("Не вдалося записати аудіокеш"))?;
        }
        if bytes == 0 {
            return Err(AudioFailure::source("Аудіоджерело порожнє"));
        }
        file.sync_all()
            .map_err(|_| AudioFailure::storage("Не вдалося завершити аудіокеш"))?;
        drop(file);
        fs::rename(&partial, &complete)
            .map_err(|_| AudioFailure::storage("Не вдалося завершити аудіокеш"))?;
        prune_audio_cache(cache_dir, &complete);
        File::open(&complete).map_err(|_| AudioFailure::storage("Не вдалося відкрити аудіокеш"))
    })();
    if result.is_err() {
        let _ = fs::remove_file(&partial);
    }
    result
}

fn prune_audio_cache(folder: &Path, keep: &Path) {
    let Ok(entries) = fs::read_dir(folder) else {
        return;
    };
    let mut files: Vec<_> = entries
        .filter_map(Result::ok)
        .filter(|entry| entry.path().extension().is_some_and(|e| e == "audio"))
        .filter_map(|entry| {
            entry
                .metadata()
                .ok()
                .map(|m| (entry.path(), m.modified().ok(), m.len()))
        })
        .collect();
    files.sort_by_key(|(_, modified, _)| *modified);
    let mut bytes: u64 = files.iter().map(|(_, _, size)| size).sum();
    let mut count = files.len();
    for (path, _, size) in files {
        if count <= 8 && bytes <= 512 * 1024 * 1024 {
            break;
        }
        if path != keep && fs::remove_file(&path).is_ok() {
            count -= 1;
            bytes = bytes.saturating_sub(size);
        }
    }
}

struct Session {
    report: ListeningReport,
    last_sent: f64,
    history_sent: bool,
}
fn emit_listening(session: &mut Option<Session>, events: &Sender<AudioEvent>) {
    if let Some(session) = session {
        if session.report.heard_seconds >= 1.0 && session.report.heard_seconds > session.last_sent {
            let history_due = session.report.heard_seconds >= 10.0 && !session.history_sent;
            let report = &session.report;
            let _ = events.send(AudioEvent::Listening {
                track: report.track.clone(),
                user_id: report.user_id.clone(),
                session_id: report.session_id.clone(),
                started_at: report.started_at,
                heard_seconds: report.heard_seconds,
                history_due,
            });
            session.last_sent = report.heard_seconds;
            session.history_sent |= history_due;
        }
    }
}

pub fn track_duration(track: &Value) -> f64 {
    if let Some(v) = track.get("duration") {
        if let Some(n) = v.as_f64() {
            if n > 0.0 {
                return if n > 10_000.0 { n / 1000.0 } else { n };
            }
        }
        if let Some(s) = v.as_str() {
            if let Ok(n) = s.parse::<f64>() {
                if n > 0.0 {
                    return if n > 10_000.0 { n / 1000.0 } else { n };
                }
            }
            let parts: Vec<&str> = s.split(':').collect();
            if parts.len() == 2 {
                if let (Ok(m), Ok(sec)) = (parts[0].parse::<f64>(), parts[1].parse::<f64>()) {
                    return m * 60.0 + sec;
                }
            } else if parts.len() == 3 {
                if let (Ok(h), Ok(m), Ok(sec)) = (
                    parts[0].parse::<f64>(),
                    parts[1].parse::<f64>(),
                    parts[2].parse::<f64>(),
                ) {
                    return h * 3600.0 + m * 60.0 + sec;
                }
            }
        }
    }
    if let Some(s) = track.get("duration_formatted").and_then(|v| v.as_str()) {
        let parts: Vec<&str> = s.split(':').collect();
        if parts.len() == 2 {
            if let (Ok(m), Ok(sec)) = (parts[0].parse::<f64>(), parts[1].parse::<f64>()) {
                return m * 60.0 + sec;
            }
        }
    }
    0.0
}

fn audio_loop(
    input: Receiver<Command>,
    events: Sender<AudioEvent>,
    loads: Sender<LoadRequest>,
    generation: Arc<AtomicU64>,
    speed_store: Arc<AtomicU32>,
    normalize_store: Arc<AtomicBool>,
    spectrum: Arc<SpectrumState>,
    dsp: Arc<DspParams>,
) {
    let mut state = PlayerState::default();
    let mut stream: Option<OutputStream> = None;
    let mut sink: Option<Sink> = None;
    let mut session: Option<Session> = None;
    let mut user_id = "guest".to_string();
    let mut wanted_playing = false;
    let mut current_generation = 0;
    let mut start = 0.0;
    let mut limit: Option<f64> = None;
    let mut clock = Instant::now();
    let mut last_position = 0.0;
    let mut heartbeat = Instant::now();
    let mut speed = f32::from_bits(speed_store.load(Ordering::Relaxed));
    let mut last_emitted: Option<PlayerState> = None;
    loop {
        let has_ab_loop = state.loop_a.is_some() && state.loop_b.is_some();
        let poll_wait = if has_ab_loop && state.playing {
            Duration::from_millis(120)
        } else if state.playing || state.loading || wanted_playing {
            Duration::from_millis(350)
        } else {
            Duration::from_millis(2000)
        };
        let command = input.recv_timeout(poll_wait);
        let elapsed = clock.elapsed().as_secs_f64();
        clock = Instant::now();
        if let Some(output) = sink.as_ref() {
            let mut position = output.get_pos().as_secs_f64();
            if let (Some(a), Some(b)) = (state.loop_a, state.loop_b) {
                if wanted_playing && b > a + 0.25 && position >= b {
                    if output.try_seek(Duration::from_secs_f64(a)).is_ok() {
                        position = a;
                        last_position = a;
                    }
                }
            }
            if let Some(session) = session.as_mut() {
                session.report.heard_seconds += audible_delta(
                    state.playing && !output.empty(),
                    state.volume,
                    position - last_position,
                    elapsed,
                );
                session.report.history_due = session.report.heard_seconds >= 10.0;
            }
            state.position = position;
            last_position = position;
            if wanted_playing
                && (output.empty() || limit.is_some_and(|seconds| position >= start + seconds))
            {
                output.pause();
                state.playing = false;
                wanted_playing = false;
                spectrum.clear();
                emit_listening(&mut session, &events);
                let _ = events.send(AudioEvent::Finished);
            }
        }
        match command {
            Ok(Command::Load {
                generation: id,
                track,
                source,
                start: position,
                limit: preview,
            }) => {
                emit_listening(&mut session, &events);
                sink.take();
                spectrum.clear();
                current_generation = id;
                start = position;
                limit = preview
                    .filter(|v| v.is_finite() && *v > 0.0)
                    .map(|v| v.min(30.0));
                let parsed_duration = track_duration(&track);
                state.track = Some(track.clone());
                state.position = start;
                state.duration = if parsed_duration > 0.0 {
                    parsed_duration
                } else {
                    0.0
                };
                state.playing = false;
                state.loading = true;
                state.status.clear();
                state.loop_a = None;
                state.loop_b = None;
                wanted_playing = true;
                session = Some(Session {
                    report: ListeningReport {
                        track,
                        user_id: user_id.clone(),
                        session_id: uuid::Uuid::new_v4().to_string(),
                        started_at: crate::library::now(),
                        heard_seconds: 0.0,
                        history_due: false,
                    },
                    last_sent: 0.0,
                    history_sent: false,
                });
                let _ = loads.send(LoadRequest {
                    generation: id,
                    source,
                });
            }
            Ok(Command::Retrying {
                generation: id,
                attempt,
                total,
            }) if id == current_generation && generation.load(Ordering::Acquire) == id => {
                state.loading = true;
                state.status = format!("Відновлюємо з’єднання. Спроба {attempt} з {total}");
            }
            Ok(Command::Retrying { .. }) => {}
            Ok(Command::Ready {
                generation: id,
                audio,
            }) if id == current_generation && generation.load(Ordering::Acquire) == id => {
                match audio {
                    Ok(prepared) => {
                        let mut duration = prepared
                            .duration
                            .map(|d| d.as_secs_f64())
                            .filter(|&d| d > 0.5)
                            .unwrap_or(state.duration);
                        if duration <= 0.5 {
                            duration = state.track.as_ref().map(track_duration).unwrap_or(0.0);
                        }
                        if stream.is_none() {
                            match OutputStreamBuilder::open_default_stream() {
                                Ok(mut device) => {
                                    device.log_on_drop(false);
                                    stream = Some(device);
                                }
                                Err(_) => {
                                    state.loading = false;
                                    state.status.clear();
                                    wanted_playing = false;
                                    let _ = events.send(AudioEvent::Error(
                                        "Немає доступного пристрою відтворення аудіо".into(),
                                    ));
                                }
                            }
                        }
                        if let Some(device) = stream.as_ref() {
                            let output = Sink::connect_new(device.mixer());
                            output.pause();
                            output.set_volume(volume_gain(state.volume));
                            output.set_speed(speed);
                            output.append(NormalizedSource::new(
                                prepared.source,
                                normalize_store.clone(),
                                prepared.gain,
                                spectrum.clone(),
                                dsp.clone(),
                                start <= 0.05,
                            ));
                            state.duration = duration;
                            if duration > 0.0 {
                                if let Some(track) = state.track.as_mut() {
                                    track["duration"] = serde_json::json!(duration);
                                }
                                if let Some(session) = session.as_mut() {
                                    session.report.track["duration"] = serde_json::json!(duration);
                                }
                            }
                            start = start.min((duration - 0.1).max(0.0));
                            if start > 0.0 {
                                if output.try_seek(Duration::from_secs_f64(start)).is_err() {
                                    start = 0.0;
                                }
                            }
                            state.position = start;
                            last_position = start;
                            clock = Instant::now();
                            heartbeat = Instant::now();
                            if wanted_playing {
                                output.play();
                            }
                            state.playing = wanted_playing;
                            state.loading = false;
                            state.status.clear();
                            sink = Some(output);
                        }
                    }
                    Err(failure) => {
                        state.loading = false;
                        state.playing = false;
                        state.status.clear();
                        wanted_playing = false;
                        // A superseded load is not an error the listener asked about.
                        if !failure.is_cancelled() {
                            let _ = events.send(AudioEvent::Error(failure.into_message()));
                        }
                    }
                }
            }
            Ok(Command::Ready { .. }) => {}
            Ok(Command::Play) => {
                wanted_playing = true;
                if let Some(sink) = &sink {
                    sink.play();
                    state.playing = true;
                }
            }
            Ok(Command::Pause) => {
                wanted_playing = false;
                state.playing = false;
                spectrum.clear();
                if let Some(sink) = &sink {
                    sink.pause();
                }
                emit_listening(&mut session, &events);
            }
            Ok(Command::Toggle) => {
                wanted_playing = !wanted_playing;
                if let Some(sink) = &sink {
                    if wanted_playing {
                        sink.play();
                    } else {
                        sink.pause();
                        spectrum.clear();
                    }
                    state.playing = wanted_playing;
                }
                if !wanted_playing {
                    emit_listening(&mut session, &events);
                }
            }
            Ok(Command::Seek(position)) => {
                if let Some(sink) = &sink {
                    let end = limit
                        .map(|seconds| start + seconds)
                        .unwrap_or(state.duration)
                        .max(0.0);
                    let target_pos = if end > 0.0 {
                        position.clamp(0.0, end)
                    } else {
                        position.max(0.0)
                    };
                    match sink.try_seek(Duration::from_secs_f64(target_pos)) {
                        Ok(()) => {
                            state.position = target_pos;
                            last_position = target_pos;
                            clock = Instant::now();
                            let _ = events.send(AudioEvent::State(state.clone()));
                        }
                        Err(error) => {
                            let _ = events.send(AudioEvent::Error(format!(
                                "Не вдалося перемотати трек: {error}"
                            )));
                        }
                    }
                } else if state.loading && state.track.is_some() {
                    start = if state.duration > 0.0 {
                        position.clamp(0.0, (state.duration - 0.01).max(0.0))
                    } else {
                        position.max(0.0)
                    };
                    state.position = start;
                    last_position = start;
                    let _ = events.send(AudioEvent::State(state.clone()));
                }
            }
            Ok(Command::Speed(value)) => {
                speed = value.clamp(0.5, 2.0);
                speed_store.store(speed.to_bits(), Ordering::Relaxed);
                if let Some(sink) = &sink {
                    sink.set_speed(speed);
                }
            }
            Ok(Command::Normalize(enabled)) => {
                normalize_store.store(enabled, Ordering::Relaxed);
            }
            Ok(Command::SetLoop { start: a, end: b }) => {
                let dur = state.duration.max(0.0);
                let clamp_pos = |v: f64| if dur > 0.0 { v.clamp(0.0, dur) } else { v.max(0.0) };
                match (a.map(clamp_pos), b.map(clamp_pos)) {
                    (Some(la), Some(lb)) if lb > la + 0.25 => {
                        state.loop_a = Some(la);
                        state.loop_b = Some(lb);
                    }
                    (Some(la), None) => {
                        state.loop_a = Some(la);
                        state.loop_b = None;
                    }
                    _ => {
                        state.loop_a = None;
                        state.loop_b = None;
                    }
                }
            }
            Ok(Command::Volume(volume)) => {
                state.volume = volume;
                if let Some(sink) = &sink {
                    sink.set_volume(volume_gain(volume));
                }
            }
            Ok(Command::Identity(user)) => {
                user_id = user;
            }
            Ok(Command::Drain(reply)) => {
                wanted_playing = false;
                state.playing = false;
                if let Some(sink) = &sink {
                    sink.pause();
                }
                let report = session.as_mut().map(|session| {
                    session.last_sent = session.report.heard_seconds;
                    session.history_sent |= session.report.history_due;
                    session.report.clone()
                });
                let _ = reply.send(report);
            }
            Ok(Command::Stop) => {
                emit_listening(&mut session, &events);
                sink.take();
                spectrum.clear();
                session = None;
                state.track = None;
                state.playing = false;
                state.loading = false;
                state.status.clear();
                state.position = 0.0;
                state.duration = 0.0;
                state.loop_a = None;
                state.loop_b = None;
                wanted_playing = false;
            }
            Ok(Command::Shutdown) | Err(mpsc::RecvTimeoutError::Disconnected) => {
                emit_listening(&mut session, &events);
                break;
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
        }
        if heartbeat.elapsed() >= Duration::from_secs(10) {
            emit_listening(&mut session, &events);
            heartbeat = Instant::now();
        }
        if last_emitted.as_ref() != Some(&state) {
            last_emitted = Some(state.clone());
            if events.send(AudioEvent::State(state.clone())).is_err() {
                break;
            }
        }
    }
}

// UI percentages describe perceived loudness; the sink accepts linear amplitude.
fn volume_gain(volume: f32) -> f32 {
    volume.clamp(0.0, 1.0).powi(2)
}

fn audible_delta(playing: bool, volume: f32, delta: f64, elapsed: f64) -> f64 {
    if playing && volume > 0.0001 && delta > 0.0 && delta <= elapsed * 1.5 + 0.15 {
        delta.min(elapsed * 1.2 + 0.02)
    } else {
        0.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // A real PCM WAV exercises both preparation paths without an audio device.
    fn wav(seconds: u32) -> File {
        let mut file = tempfile::tempfile().unwrap();
        let bytes = seconds * 44100 * 2 * 2;
        file.write_all(b"RIFF").unwrap();
        file.write_all(&(36 + bytes).to_le_bytes()).unwrap();
        file.write_all(b"WAVEfmt ").unwrap();
        file.write_all(&16u32.to_le_bytes()).unwrap();
        file.write_all(&1u16.to_le_bytes()).unwrap();
        file.write_all(&2u16.to_le_bytes()).unwrap();
        file.write_all(&44100u32.to_le_bytes()).unwrap();
        file.write_all(&176400u32.to_le_bytes()).unwrap();
        file.write_all(&4u16.to_le_bytes()).unwrap();
        file.write_all(&16u16.to_le_bytes()).unwrap();
        file.write_all(b"data").unwrap();
        file.write_all(&bytes.to_le_bytes()).unwrap();
        file.set_len(44 + bytes as u64).unwrap();
        file.seek(SeekFrom::Start(0)).unwrap();
        file
    }

    #[test]
    fn ordinary_songs_remain_file_backed_and_seekable() {
        let mut audio = decode_ahead(wav(180), &AtomicU64::new(1), 1).unwrap();
        assert!(audio.gain.is_none(), "long songs must not retain a full PCM buffer");
        assert_eq!(audio.source.channels(), 2);
        assert_eq!(audio.source.sample_rate(), 44100);
        audio.source.try_seek(Duration::from_secs(42)).unwrap();
        assert!(audio.source.next().is_some());
    }

    #[test]
    fn short_clips_keep_precomputed_normalization() {
        let audio = decode_ahead(wav(1), &AtomicU64::new(1), 1).unwrap();
        assert!(audio.gain.is_some());
        assert_eq!(audio.duration, Some(Duration::from_secs(1)));
    }

    #[test]
    fn retry_delay_grows_then_caps() {
        assert_eq!(retry_delay(0), Duration::from_millis(400));
        assert_eq!(retry_delay(1), Duration::from_millis(800));
        assert_eq!(retry_delay(2), Duration::from_millis(1600));
        assert_eq!(retry_delay(3), Duration::from_millis(3200));
        assert_eq!(retry_delay(4), MAX_RETRY_DELAY);
        assert_eq!(retry_delay(u32::MAX), MAX_RETRY_DELAY);
    }

    #[test]
    fn only_transport_failures_are_retried() {
        assert!(AudioFailure::network("timeout").retryable());
        assert!(!AudioFailure::source("404").retryable());
        assert!(!AudioFailure::decode("bad container").retryable());
        assert!(!AudioFailure::storage("no space").retryable());
        assert!(!AudioFailure::cancelled().retryable());
        assert!(AudioFailure::cancelled().is_cancelled());
    }

    #[test]
    fn retry_wait_aborts_on_new_generation() {
        let generation = AtomicU64::new(1);
        assert!(!wait_for_retry(3, &generation, 0));
        assert!(wait_for_retry(0, &generation, 1));
    }

    #[test]
    fn attempt_budget_covers_three_retries() {
        assert_eq!(MAX_LOAD_ATTEMPTS, 4);
    }

    #[test]
    fn spectrum_fft_detects_sine_wave_and_clears() {
        let spectrum = SpectrumState::new();
        let mut sine = [0.0f32; FFT_SIZE];
        for (i, sample) in sine.iter_mut().enumerate() {
            *sample = (TAU * 440.0 * i as f32 / 44_100.0).sin() * 0.8;
        }
        spectrum.push_window(&sine);
        let mut bands = [0.0f32; SPECTRUM_BANDS];
        assert_eq!(spectrum.snapshot(&mut bands), SPECTRUM_BANDS);
        let peak = bands.iter().copied().fold(0.0f32, f32::max);
        assert!(peak > 0.25, "expected visible FFT peak for 440Hz sine, got {peak}");
        spectrum.clear();
        spectrum.snapshot(&mut bands);
        assert!(bands.iter().all(|&v| v == 0.0));
    }

    #[test]
    fn corrupt_riff_list_chunk_is_sanitized_and_decoded() {
        let mut file = tempfile::tempfile().unwrap();
        let data_bytes = 44100u32 * 2 * 2; // 1s stereo 16-bit PCM
        // Construct a malformed LIST/INFO chunk whose inner subchunk size exceeds the LIST length.
        let mut list_body = Vec::new();
        list_body.extend_from_slice(b"INFO");
        list_body.extend_from_slice(b"INAM");
        list_body.extend_from_slice(&9999u32.to_le_bytes()); // exceeds parent LIST chunk!
        list_body.extend_from_slice(b"test");
        let list_chunk_len = list_body.len() as u32;
        let riff_len = 4 + 24 + (8 + list_chunk_len) + (8 + data_bytes);
        file.write_all(b"RIFF").unwrap();
        file.write_all(&riff_len.to_le_bytes()).unwrap();
        file.write_all(b"WAVEfmt ").unwrap();
        file.write_all(&16u32.to_le_bytes()).unwrap();
        file.write_all(&1u16.to_le_bytes()).unwrap();
        file.write_all(&2u16.to_le_bytes()).unwrap();
        file.write_all(&44100u32.to_le_bytes()).unwrap();
        file.write_all(&176400u32.to_le_bytes()).unwrap();
        file.write_all(&4u16.to_le_bytes()).unwrap();
        file.write_all(&16u16.to_le_bytes()).unwrap();
        file.write_all(b"LIST").unwrap();
        file.write_all(&list_chunk_len.to_le_bytes()).unwrap();
        file.write_all(&list_body).unwrap();
        file.write_all(b"data").unwrap();
        file.write_all(&data_bytes.to_le_bytes()).unwrap();
        file.write_all(&vec![0u8; data_bytes as usize]).unwrap();
        file.seek(SeekFrom::Start(0)).unwrap();

        // Confirm raw Decoder rejects it with the exact RIFF LIST error, and decode_ahead recovers.
        let probe = file.try_clone().unwrap();
        assert!(Decoder::try_from(probe).is_err());
        file.seek(SeekFrom::Start(0)).unwrap();
        let audio = decode_ahead(file, &AtomicU64::new(1), 1).unwrap();
        assert_eq!(audio.source.channels(), 2);
        assert_eq!(audio.source.sample_rate(), 44100);
        assert_eq!(audio.duration, Some(Duration::from_secs(1)));
    }

    #[test]
    fn dsp_bass_boost_increases_low_energy_without_clipping() {
        let mut raw = Vec::with_capacity(44_100 * 2);
        for i in 0..22_050 {
            let s = (TAU * 70.0 * i as f32 / 44_100.0).sin() * 0.45;
            raw.push(s);
            raw.push(s);
        }
        let dry_rms = (raw.iter().map(|s| s * s).sum::<f32>() / raw.len() as f32).sqrt();
        let buf = rodio::buffer::SamplesBuffer::new(2, 44_100, raw);
        let dsp = Arc::new(DspParams::new());
        dsp.update(7.0, 0.0, 0.0, 1.0, false);
        let src = NormalizedSource::new(
            buf,
            Arc::new(AtomicBool::new(false)),
            None,
            Arc::new(SpectrumState::new()),
            dsp,
            false,
        );
        let out: Vec<f32> = src.collect();
        let wet_rms = (out.iter().map(|s| s * s).sum::<f32>() / out.len() as f32).sqrt();
        let max_abs = out.iter().map(|s| s.abs()).fold(0.0f32, f32::max);
        assert!(wet_rms > dry_rms * 1.4, "bass boost should lift 70Hz energy: dry={dry_rms}, wet={wet_rms}");
        assert!(max_abs <= 1.0, "soft limiter must prevent clipping: max={max_abs}");
    }

    #[test]
    fn dsp_reverb_adds_tail_and_stays_bounded() {
        let mut raw = vec![0.0f32; 44_100 * 2];
        for i in 0..200 {
            raw[i * 2] = 0.7;
            raw[i * 2 + 1] = 0.7;
        }
        let buf = rodio::buffer::SamplesBuffer::new(2, 44_100, raw);
        let dsp = Arc::new(DspParams::new());
        dsp.update(0.0, 0.0, 0.45, 1.2, false);
        let src = NormalizedSource::new(
            buf,
            Arc::new(AtomicBool::new(false)),
            None,
            Arc::new(SpectrumState::new()),
            dsp,
            false,
        );
        let out: Vec<f32> = src.collect();
        let tail_energy: f32 = out[4000..16000].iter().map(|s| s.abs()).sum();
        let max_abs = out.iter().map(|s| s.abs()).fold(0.0f32, f32::max);
        assert!(tail_energy > 1.0, "reverb must produce an audible tail: {tail_energy}");
        assert!(max_abs <= 1.0, "reverb output must stay bounded: {max_abs}");
    }

    #[test]
    fn dsp_leading_silence_trim_preserves_stereo_alignment() {
        let mut raw = vec![0.0f32; 2000]; // 1000 silent stereo frames
        raw.extend_from_slice(&[0.5, -0.5, 0.25, -0.25]);
        let buf = rodio::buffer::SamplesBuffer::new(2, 44_100, raw);
        let dsp = Arc::new(DspParams::new());
        dsp.update(0.0, 0.0, 0.0, 1.0, true);
        let src = NormalizedSource::new(
            buf,
            Arc::new(AtomicBool::new(false)),
            None,
            Arc::new(SpectrumState::new()),
            dsp,
            true,
        );
        let out: Vec<f32> = src.collect();
        assert_eq!(out.len(), 4);
        assert!((out[0] - 0.5).abs() < 1e-4 && (out[1] + 0.5).abs() < 1e-4);
    }
}

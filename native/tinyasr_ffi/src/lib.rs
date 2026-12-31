//! Clean C ABI wrapper around `tinyasr` for Flutter `dart:ffi` (Android .so, iOS .a, Linux .so).
//!
//! Adds convenience entrypoints for PCM16 audio (what iOS/Android recorders produce)
//! and multi-chunk WAV transcription while keeping tinyasr's bounded ~2-3 MiB RAM sliding window.

use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::Read;
use std::os::raw::c_char;
use std::ptr;
use std::slice;

use tinyasr::{Models, Transcription, Word};

mod dsp;
use dsp::ConferenceAudioEnhancer;

pub struct FfiModels {
    inner: Box<Models>,
}

pub struct FfiFileJob {
    // Holds the transcription tied to the lifetime of FfiModels.
    // Caller must free FfiFileJob before freeing FfiModels.
    inner: Transcription<'static>,
    enhancer: ConferenceAudioEnhancer,
    enhance_enabled: bool,
    out_buf: Vec<u8>,
}

unsafe fn cstr_to_str<'a>(p: *const c_char) -> &'a str {
    if p.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("")
}

unsafe fn write_err(msg: &str, err: *mut c_char, err_len: usize) {
    if err.is_null() || err_len == 0 {
        return;
    }
    let mut n = msg.len().min(err_len - 1);
    while n > 0 && !msg.is_char_boundary(n) {
        n -= 1;
    }
    unsafe {
        ptr::copy_nonoverlapping(msg.as_ptr(), err as *mut u8, n);
        *err.add(n) = 0;
    }
}

fn json_escape(s: &str, out: &mut String) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn words_to_json(words: &[Word]) -> String {
    let mut out = String::with_capacity(words.len() * 32 + 2);
    out.push('[');
    for (i, w) in words.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str("{\"text\":");
        json_escape(&w.text, &mut out);
        out.push_str(&format!(",\"start\":{:.3},\"end\":{:.3}", w.start, w.end));
        if w.join {
            out.push_str(",\"join\":true");
        }
        out.push('}');
    }
    out.push(']');
    out
}

#[unsafe(no_mangle)]
pub extern "C" fn ta_version() -> u32 {
    tinyasr::version()
}

/// Load ASR (.tzf), Silero VAD (.onnx), and optional paragrapher (.tpar) from disk paths.
/// Returns NULL on error and writes UTF-8 message to `err`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_models_load(
    asr_path: *const c_char,
    vad_path: *const c_char,
    para_path: *const c_char,
    threads: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut FfiModels {
    let asr = unsafe { cstr_to_str(asr_path) };
    let vad = unsafe { cstr_to_str(vad_path) };
    let para = unsafe { cstr_to_str(para_path) };

    let mut models = match Models::load_file(asr, vad) {
        Ok(m) => m,
        Err(e) => {
            unsafe { write_err(&e, err, err_len) };
            return ptr::null_mut();
        }
    };

    if !para.is_empty() {
        if let Err(e) = models.set_para_file(Some(std::path::Path::new(para))) {
            unsafe { write_err(&e, err, err_len) };
            return ptr::null_mut();
        }
    }

    if threads > 0 {
        models.set_threads(threads as usize);
    }

    Box::into_raw(Box::new(FfiModels {
        inner: Box::new(models),
    }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_models_free(m: *mut FfiModels) {
    if !m.is_null() {
        drop(unsafe { Box::from_raw(m) });
    }
}

/// Returns comma-separated language codes supported by the loaded model (caller must free with `ta_string_free`).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_models_langs(m: *const FfiModels) -> *mut c_char {
    if m.is_null() {
        return ptr::null_mut();
    }
    let models = unsafe { &(*m).inner };
    let joined = models.langs().join(",");
    CString::new(joined).map_or(ptr::null_mut(), |s| s.into_raw())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

/// Create a full-context file transcription job (bounded ~2-3 MiB RAM even for hours of audio).
/// `beam`: 0 uses default (4); 1 is greedy/fastest.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_new(
    m: *const FfiModels,
    lang: *const c_char,
    beam: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut FfiFileJob {
    if m.is_null() {
        unsafe { write_err("models pointer is null", err, err_len) };
        return ptr::null_mut();
    }
    let models_ref: &'static Models = unsafe { &*(&*(*m).inner as *const Models) };
    let lang_str = unsafe { cstr_to_str(lang) };
    let beam_val = if beam == 0 {
        tinyasr::DEFAULT_BEAM
    } else {
        beam as usize
    };

    match Transcription::new(models_ref, lang_str, beam_val) {
        Ok(job) => Box::into_raw(Box::new(FfiFileJob {
            inner: job,
            enhancer: ConferenceAudioEnhancer::new_16k(),
            enhance_enabled: true,
            out_buf: Vec::new(),
        })),
        Err(e) => {
            unsafe { write_err(&e, err, err_len) };
            ptr::null_mut()
        }
    }
}

/// Set far-field conference audio enhancement mode:
/// - `0`: disabled
/// - `1` (default): balanced conference boost (85 Hz HPF + up to +26.8 dB lookahead RMS norm)
/// - `2`: ultra far-field boost (85 Hz HPF + up to +34 dB lookahead RMS norm)
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_set_enhance(job: *mut FfiFileJob, mode: i32) {
    if !job.is_null() {
        let j = unsafe { &mut *job };
        j.enhance_enabled = mode != 0;
        if mode > 0 {
            j.enhancer.set_mode(mode);
        }
    }
}

/// Set optional context biasing (meeting title, participants/agenda, domain terms).
/// `score <= 0` uses tinyasr default (1.5).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_set_context(
    job: *mut FfiFileJob,
    title: *const c_char,
    description: *const c_char,
    caption: *const c_char,
    score: f32,
) {
    if job.is_null() {
        return;
    }
    let j = unsafe { &mut *job };
    let t = unsafe { cstr_to_str(title) };
    let d = unsafe { cstr_to_str(description) };
    let c = unsafe { cstr_to_str(caption) };
    let s = if score <= 0.0 {
        tinyasr::DEFAULT_CONTEXT_SCORE
    } else {
        score
    };
    let mut sources: Vec<(&str, f32)> = Vec::new();
    if !t.is_empty() {
        sources.push((t, 2.0));
    }
    if !c.is_empty() {
        sources.push((c, 1.3));
    }
    if !d.is_empty() {
        sources.push((d, 1.0));
    }
    j.inner.set_context(&sources, s);
}

/// Push 16 kHz mono float32 samples in [-1.0, 1.0].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_push_f32(
    job: *mut FfiFileJob,
    pcm: *const f32,
    n_samples: usize,
) {
    if job.is_null() || pcm.is_null() || n_samples == 0 {
        return;
    }
    let samples = unsafe { slice::from_raw_parts(pcm, n_samples) };
    let j = unsafe { &mut *job };
    if j.enhance_enabled {
        let mut buf = Vec::with_capacity(16_000.min(n_samples));
        for chunk in samples.chunks(16_000) {
            buf.clear();
            buf.extend_from_slice(chunk);
            j.enhancer.process_in_place(&mut buf);
            j.inner.push(&buf);
        }
    } else {
        j.inner.push(samples);
    }
}

/// Push 16 kHz mono signed 16-bit PCM samples (native mobile AudioRecord / AVAudioEngine format).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_push_pcm16(
    job: *mut FfiFileJob,
    pcm: *const i16,
    n_samples: usize,
) {
    if job.is_null() || pcm.is_null() || n_samples == 0 {
        return;
    }
    let raw = unsafe { slice::from_raw_parts(pcm, n_samples) };
    // Convert in bounded 16000-sample (1s) batches to avoid large temporary allocations.
    let mut fbuf = Vec::with_capacity(16_000.min(n_samples));
    let j = unsafe { &mut *job };
    for chunk in raw.chunks(16_000) {
        fbuf.clear();
        fbuf.extend(chunk.iter().map(|&s| (s as f32) / 32768.0));
        if j.enhance_enabled {
            j.enhancer.process_in_place(&mut fbuf);
        }
        j.inner.push(&fbuf);
    }
}

/// Push a 16 kHz mono 16-bit PCM WAV file from disk directly into the transcription job.
/// Returns 1 on success, 0 on error (message written to `err`).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_push_wav_file(
    job: *mut FfiFileJob,
    wav_path: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    if job.is_null() {
        unsafe { write_err("job pointer is null", err, err_len) };
        return 0;
    }
    let path = unsafe { cstr_to_str(wav_path) };
    let mut file = match File::open(path) {
        Ok(f) => f,
        Err(e) => {
            unsafe { write_err(&format!("failed to open WAV {path}: {e}"), err, err_len) };
            return 0;
        }
    };

    let mut header = [0u8; 12];
    if let Err(e) = file.read_exact(&mut header) {
        unsafe { write_err(&format!("invalid WAV header: {e}"), err, err_len) };
        return 0;
    }
    if &header[0..4] != b"RIFF" || &header[8..12] != b"WAVE" {
        unsafe { write_err("file is not a RIFF WAVE file", err, err_len) };
        return 0;
    }

    let mut channels: u16 = 0;
    let mut sample_rate: u32 = 0;
    let mut bits_per_sample: u16 = 0;
    let mut audio_format: u16 = 0;
    let mut data_size: usize = 0;
    let mut found_data = false;

    while !found_data {
        let mut chunk_hdr = [0u8; 8];
        if file.read_exact(&mut chunk_hdr).is_err() {
            break;
        }
        let id = &chunk_hdr[0..4];
        let size = u32::from_le_bytes(chunk_hdr[4..8].try_into().unwrap()) as usize;
        if id == b"fmt " {
            let mut fmt_buf = vec![0u8; size];
            if let Err(e) = file.read_exact(&mut fmt_buf) {
                unsafe { write_err(&format!("failed reading fmt chunk: {e}"), err, err_len) };
                return 0;
            }
            if fmt_buf.len() < 16 {
                unsafe { write_err("fmt chunk too short", err, err_len) };
                return 0;
            }
            audio_format = u16::from_le_bytes([fmt_buf[0], fmt_buf[1]]);
            channels = u16::from_le_bytes([fmt_buf[2], fmt_buf[3]]);
            sample_rate = u32::from_le_bytes([fmt_buf[4], fmt_buf[5], fmt_buf[6], fmt_buf[7]]);
            bits_per_sample = u16::from_le_bytes([fmt_buf[14], fmt_buf[15]]);
        } else if id == b"data" {
            data_size = size;
            found_data = true;
        } else {
            let skip = size + (size % 2);
            let mut discard = vec![0u8; skip];
            if file.read_exact(&mut discard).is_err() {
                break;
            }
        }
    }

    if !found_data {
        unsafe { write_err("WAV data chunk not found", err, err_len) };
        return 0;
    }
    if audio_format != 1 || bits_per_sample != 16 {
        unsafe {
            write_err(
                &format!("expected PCM16 WAV (got format={audio_format}, bits={bits_per_sample})"),
                err,
                err_len,
            )
        };
        return 0;
    }
    if sample_rate != 16_000 {
        unsafe {
            write_err(
                &format!("expected 16000 Hz WAV (got {sample_rate} Hz)"),
                err,
                err_len,
            )
        };
        return 0;
    }
    if channels != 1 && channels != 2 {
        unsafe { write_err(&format!("unsupported channel count: {channels}"), err, err_len) };
        return 0;
    }

    let j = unsafe { &mut *job };
    let frame_bytes = (channels as usize) * 2;
    let mut byte_buf = vec![0u8; 16_000 * frame_bytes];
    let mut float_buf = Vec::with_capacity(16_000);
    let mut remaining = data_size;

    while remaining > 0 {
        let to_read = remaining.min(byte_buf.len());
        let n = match file.read(&mut byte_buf[..to_read]) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) => {
                unsafe { write_err(&format!("WAV read error: {e}"), err, err_len) };
                return 0;
            }
        };
        remaining -= n;
        let frames = n / frame_bytes;
        float_buf.clear();
        for i in 0..frames {
            let off = i * frame_bytes;
            let sample = if channels == 1 {
                i16::from_le_bytes([byte_buf[off], byte_buf[off + 1]]) as f32 / 32768.0
            } else {
                let l = i16::from_le_bytes([byte_buf[off], byte_buf[off + 1]]) as f32;
                let r = i16::from_le_bytes([byte_buf[off + 2], byte_buf[off + 3]]) as f32;
                ((l + r) * 0.5) / 32768.0
            };
            float_buf.push(sample);
        }
        if j.enhance_enabled {
            j.enhancer.process_in_place(&mut float_buf);
        }
        j.inner.push(&float_buf);
    }

    1
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_finish(job: *mut FfiFileJob) {
    if !job.is_null() {
        unsafe { (*job).inner.finish() };
    }
}

/// Drain the next decoded piece as a UTF-8 JSON array of `{"text","start","end","join"?}`.
/// Pointer is valid until the next call on `job`. Returns NULL when no piece is ready.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_next(job: *mut FfiFileJob) -> *const c_char {
    if job.is_null() {
        return ptr::null();
    }
    let j = unsafe { &mut *job };
    match j.inner.next() {
        Some(words) => {
            let json = words_to_json(&words);
            j.out_buf.clear();
            j.out_buf.extend_from_slice(json.as_bytes());
            j.out_buf.push(0);
            j.out_buf.as_ptr() as *const c_char
        }
        None => ptr::null(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_progress(job: *const FfiFileJob) -> f32 {
    if job.is_null() {
        return -1.0;
    }
    let f = unsafe { &(*job).inner };
    if f.duration() > 0.0 {
        (f.position() / f.duration()).min(1.0)
    } else {
        1.0
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_position(job: *const FfiFileJob) -> f32 {
    if job.is_null() {
        return -1.0;
    }
    unsafe { (*job).inner.position() }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_file_free(job: *mut FfiFileJob) {
    if !job.is_null() {
        drop(unsafe { Box::from_raw(job) });
    }
}

// --- Spoken Language Identification (`tinylid`, 78 languages, ~3.9 MiB) ---

pub struct FfiLid {
    inner: tinyasr::lid::Model,
}

/// Load `tinylid.bin` and optional `silero_vad.onnx` (recommended so music/noise/silence are ignored).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_lid_load(
    lid_path: *const c_char,
    vad_path: *const c_char,
    threads: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut FfiLid {
    let lp = unsafe { cstr_to_str(lid_path) };
    let vp = unsafe { cstr_to_str(vad_path) };

    let mut model = match tinyasr::lid::Model::from_file(lp) {
        Ok(m) => m,
        Err(e) => {
            unsafe { write_err(&format!("failed to load tinylid {lp}: {e}"), err, err_len) };
            return ptr::null_mut();
        }
    };

    if !vp.is_empty() {
        match std::fs::read(vp) {
            Ok(bytes) => {
                if let Err(e) = model.set_vad(&bytes) {
                    unsafe { write_err(&format!("failed to set tinylid VAD: {e}"), err, err_len) };
                    return ptr::null_mut();
                }
            }
            Err(e) => {
                unsafe { write_err(&format!("failed reading VAD {vp}: {e}"), err, err_len) };
                return ptr::null_mut();
            }
        }
    }

    if threads > 0 {
        model.set_threads(threads as usize);
    }

    Box::into_raw(Box::new(FfiLid { inner: model }))
}

/// Detect which language from comma-separated `candidates` (e.g. "vi,en,ja,ko,zh") is spoken in
/// 16 kHz mono float32 audio. Writes NUL-terminated code to `lang_out` and probability to `prob_out`.
/// Returns 1 if speech was detected, 0 if silence / no match, -1 on invalid args.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_lid_detect_f32(
    lid: *const FfiLid,
    pcm: *const f32,
    n_samples: usize,
    candidates: *const c_char,
    lang_out: *mut c_char,
    lang_out_len: usize,
    prob_out: *mut f32,
) -> i32 {
    if lid.is_null() || pcm.is_null() || lang_out.is_null() || lang_out_len == 0 {
        return -1;
    }
    unsafe { *lang_out = 0 };
    if n_samples == 0 {
        return 0;
    }

    let samples = unsafe { slice::from_raw_parts(pcm, n_samples) };
    let cand_str = unsafe { cstr_to_str(candidates) };
    let cand_vec: Vec<&str> = cand_str
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();

    let model = unsafe { &(*lid).inner };
    match model.detect(samples, &cand_vec) {
        Some((lang, prob)) => {
            unsafe { write_err(&lang, lang_out, lang_out_len) };
            if !prob_out.is_null() {
                unsafe { *prob_out = prob };
            }
            1
        }
        None => 0,
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_lid_free(lid: *mut FfiLid) {
    if !lid.is_null() {
        drop(unsafe { Box::from_raw(lid) });
    }
}

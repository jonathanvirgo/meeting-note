//! Quick CLI to test Vietnamese tinyasr transcription locally on a 16 kHz mono PCM16 WAV file.
//!
//! Usage:
//!   cargo run --release --bin tinyasr_test -- <models_dir> <wav_path> [lang] [context_title]

use std::env;
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::time::Instant;

use tinyasr::{Models, Transcription};

fn read_wav_16k_mono(path: &Path) -> Result<Vec<f32>, String> {
    let mut f = File::open(path).map_err(|e| format!("open {}: {e}", path.display()))?;
    let mut bytes = Vec::new();
    f.read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    if bytes.len() < 44 || &bytes[0..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err("Not a valid RIFF/WAVE file".into());
    }
    let mut pos = 12;
    let mut channels = 1u16;
    let mut sample_rate = 0u32;
    let mut bits = 16u16;
    let mut data_slice: Option<&[u8]> = None;

    while pos + 8 <= bytes.len() {
        let id = &bytes[pos..pos + 4];
        let size = u32::from_le_bytes(bytes[pos + 4..pos + 8].try_into().unwrap()) as usize;
        pos += 8;
        if pos + size > bytes.len() {
            break;
        }
        if id == b"fmt " && size >= 16 {
            channels = u16::from_le_bytes([bytes[pos + 2], bytes[pos + 3]]);
            sample_rate = u32::from_le_bytes(bytes[pos + 4..pos + 8].try_into().unwrap());
            bits = u16::from_le_bytes([bytes[pos + 14], bytes[pos + 15]]);
        } else if id == b"data" {
            data_slice = Some(&bytes[pos..pos + size]);
            break;
        }
        pos += size + (size % 2);
    }

    if sample_rate != 16_000 || bits != 16 {
        return Err(format!(
            "Expected 16000 Hz PCM16 WAV, got {sample_rate} Hz {bits}-bit"
        ));
    }
    let data = data_slice.ok_or("Missing data chunk")?;
    let frame = (channels as usize) * 2;
    let mut out = Vec::with_capacity(data.len() / frame);
    for chunk in data.chunks_exact(frame) {
        let s = if channels == 1 {
            i16::from_le_bytes([chunk[0], chunk[1]]) as f32 / 32768.0
        } else {
            let l = i16::from_le_bytes([chunk[0], chunk[1]]) as f32;
            let r = i16::from_le_bytes([chunk[2], chunk[3]]) as f32;
            ((l + r) * 0.5) / 32768.0
        };
        out.push(s);
    }
    Ok(out)
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 3 {
        eprintln!(
            "Usage: {} <models_dir> <wav_path> [lang=vi] [context_title]",
            args[0]
        );
        std::process::exit(1);
    }
    let models_dir = Path::new(&args[1]);
    let wav_path = Path::new(&args[2]);
    let lang = args.get(3).map(String::as_str).unwrap_or("vi");
    let ctx_title = args.get(4).map(String::as_str);

    let asr_path = models_dir.join(format!("{lang}.tzf"));
    let vad_path = models_dir.join("silero_vad.onnx");
    let para_path = models_dir.join("tinypar.tpar");

    let t0 = Instant::now();
    let mut models = Models::load_file(
        asr_path.to_str().unwrap(),
        vad_path.to_str().unwrap(),
    )
    .expect("Failed to load tinyasr models");
    if para_path.exists() {
        models
            .set_para_file(Some(para_path.as_path()))
            .expect("Failed to load tinypar");
    }
    let threads = std::thread::available_parallelism()
        .map(|n| n.get().min(4))
        .unwrap_or(2);
    models.set_threads(threads);

    println!(
        "Loaded tinyasr v{} (langs={:?}, threads={}) in {:.2?}",
        tinyasr::version(),
        models.langs(),
        threads,
        t0.elapsed()
    );

    let samples = read_wav_16k_mono(wav_path).expect("Failed to read WAV");
    let audio_sec = samples.len() as f32 / 16_000.0;
    println!("Audio duration: {:.2}s ({} samples)", audio_sec, samples.len());

    let t1 = Instant::now();
    let mut job = Transcription::new(&models, lang, tinyasr::DEFAULT_BEAM)
        .expect("Failed to start transcription");
    if let Some(title) = ctx_title {
        job.set_context(&[(title, 2.0)], tinyasr::DEFAULT_CONTEXT_SCORE);
    }

    let mut transcript = String::new();
    for chunk in samples.chunks(16_000 * 5) {
        job.push(chunk);
        while let Some(words) = job.next() {
            for w in words {
                if !transcript.is_empty() && !w.join && !transcript.ends_with('\n') {
                    transcript.push(' ');
                }
                transcript.push_str(&w.text);
            }
        }
    }
    job.finish();
    while let Some(words) = job.next() {
        for w in words {
            if !transcript.is_empty() && !w.join && !transcript.ends_with('\n') {
                transcript.push(' ');
            }
            transcript.push_str(&w.text);
        }
    }

    let elapsed = t1.elapsed();
    let rtf = if elapsed.as_secs_f32() > 0.0 {
        audio_sec / elapsed.as_secs_f32()
    } else {
        0.0
    };
    println!("Decoded in {:.2?} ({:.1}x realtime)", elapsed, rtf);
    println!("--- TRANSCRIPT ---");
    println!("{transcript}");
}

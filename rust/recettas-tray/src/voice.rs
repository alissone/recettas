//! Speak instead of type: record the default microphone with the waveIn
//! API (part of Windows), save a 16 kHz mono WAV, and transcribe it on
//! this PC with the worker's Parakeet v3 (transcriber/speech.py hear), the
//! same engine the phone's voice messages go through. The text lands in
//! the input box to check before sending, so the reply is a normal one
//! (formatted, no text-to-speech).

use std::mem::{size_of, zeroed};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::Duration;

use windows_sys::Win32::Media::Audio::*;

const RATE: u32 = 16_000;
const CHUNK: usize = (RATE / 10) as usize; // 100 ms of samples per buffer
const BUFFERS: usize = 8;
pub const MAX_SECONDS: u32 = 300;
const WAVE_FORMAT_PCM: u16 = 1;
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

pub struct Recording {
    stop: Arc<AtomicBool>,
    /// Loudest sample of the last buffer, 0..=32767 (for the level shown).
    pub level: Arc<AtomicU32>,
    thread: JoinHandle<Result<Vec<i16>, String>>,
}

impl Recording {
    /// Stops and returns the samples.
    pub fn finish(self) -> Result<Vec<i16>, String> {
        self.stop.store(true, Ordering::SeqCst);
        self.thread.join().map_err(|_| "A gravação falhou".to_string())?
    }
}

/// Starts recording the default input device.
pub fn start() -> Result<Recording, String> {
    let stop = Arc::new(AtomicBool::new(false));
    let level = Arc::new(AtomicU32::new(0));
    let (ready_tx, ready_rx) = std::sync::mpsc::channel();
    let (s, l) = (stop.clone(), level.clone());
    let thread = std::thread::spawn(move || record(s, l, ready_tx));
    // The thread says whether the device opened.
    match ready_rx.recv_timeout(Duration::from_secs(5)) {
        Ok(Ok(())) => Ok(Recording { stop, level, thread }),
        Ok(Err(e)) => Err(e),
        Err(_) => Err("O microfone não respondeu".into()),
    }
}

fn record(
    stop: Arc<AtomicBool>,
    level: Arc<AtomicU32>,
    ready: std::sync::mpsc::Sender<Result<(), String>>,
) -> Result<Vec<i16>, String> {
    unsafe {
        let fmt = WAVEFORMATEX {
            wFormatTag: WAVE_FORMAT_PCM,
            nChannels: 1,
            nSamplesPerSec: RATE,
            nAvgBytesPerSec: RATE * 2,
            nBlockAlign: 2,
            wBitsPerSample: 16,
            cbSize: 0,
        };
        let mut hwi: HWAVEIN = zeroed();
        let rc = waveInOpen(&mut hwi, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL);
        if rc != 0 {
            let e = format!("Nenhum microfone disponível (erro {rc})");
            let _ = ready.send(Err(e.clone()));
            return Err(e);
        }
        // Buffers and headers stay put (boxed) while Windows fills them.
        let mut data: Vec<Box<[i16]>> = (0..BUFFERS).map(|_| vec![0i16; CHUNK].into_boxed_slice()).collect();
        let mut headers: Vec<Box<WAVEHDR>> = Vec::new();
        let hsize = size_of::<WAVEHDR>() as u32;
        for buf in data.iter_mut() {
            let mut h: Box<WAVEHDR> = Box::new(zeroed());
            h.lpData = buf.as_mut_ptr() as *mut u8;
            h.dwBufferLength = (CHUNK * 2) as u32;
            waveInPrepareHeader(hwi, &mut *h, hsize);
            waveInAddBuffer(hwi, &mut *h, hsize);
            headers.push(h);
        }
        waveInStart(hwi);
        let _ = ready.send(Ok(()));

        let mut out: Vec<i16> = Vec::new();
        let take = |h: &mut WAVEHDR, out: &mut Vec<i16>| {
            let n = h.dwBytesRecorded as usize / 2;
            let samples = std::slice::from_raw_parts(h.lpData as *const i16, n);
            let peak = samples.iter().map(|s| s.unsigned_abs() as u32).max().unwrap_or(0);
            level.store(peak, Ordering::Relaxed);
            out.extend_from_slice(samples);
        };
        let mut next = 0;
        while !stop.load(Ordering::SeqCst) && out.len() < (RATE * MAX_SECONDS) as usize {
            let h = &mut headers[next];
            if h.dwFlags & WHDR_DONE != 0 {
                take(h, &mut out);
                h.dwFlags &= !WHDR_DONE;
                h.dwBytesRecorded = 0;
                waveInAddBuffer(hwi, &mut **h, hsize);
                next = (next + 1) % BUFFERS;
            } else {
                std::thread::sleep(Duration::from_millis(15));
            }
        }
        // Reset returns the partly filled buffers, in order.
        waveInReset(hwi);
        for k in 0..BUFFERS {
            let h = &mut headers[(next + k) % BUFFERS];
            if h.dwFlags & WHDR_DONE != 0 && h.dwBytesRecorded > 0 {
                take(h, &mut out);
            }
        }
        for h in headers.iter_mut() {
            waveInUnprepareHeader(hwi, &mut **h, hsize);
        }
        waveInClose(hwi);
        drop(data);
        Ok(out)
    }
}

pub fn write_wav(path: &Path, samples: &[i16]) -> std::io::Result<()> {
    let bytes = (samples.len() * 2) as u32;
    let mut w = Vec::with_capacity(44 + bytes as usize);
    w.extend_from_slice(b"RIFF");
    w.extend_from_slice(&(36 + bytes).to_le_bytes());
    w.extend_from_slice(b"WAVEfmt ");
    w.extend_from_slice(&16u32.to_le_bytes());
    w.extend_from_slice(&1u16.to_le_bytes()); // PCM
    w.extend_from_slice(&1u16.to_le_bytes()); // mono
    w.extend_from_slice(&RATE.to_le_bytes());
    w.extend_from_slice(&(RATE * 2).to_le_bytes());
    w.extend_from_slice(&2u16.to_le_bytes());
    w.extend_from_slice(&16u16.to_le_bytes());
    w.extend_from_slice(b"data");
    w.extend_from_slice(&bytes.to_le_bytes());
    for s in samples {
        w.extend_from_slice(&s.to_le_bytes());
    }
    std::fs::write(path, w)
}

/// The worker folder (transcriber/), found next to the repo this exe was
/// built in, or RECETTAS_TRANSCRIBER.
fn transcriber_dir() -> Option<PathBuf> {
    if let Some(dir) = std::env::var_os("RECETTAS_TRANSCRIBER") {
        return Some(PathBuf::from(dir));
    }
    let exe = std::env::current_exe().ok()?;
    exe.ancestors()
        .map(|d| d.join("transcriber"))
        .find(|d| d.join("speech.py").exists())
}

/// Transcribes the samples with Parakeet v3 (Portuguese or English, found
/// by itself). Blocks for a few seconds: call it off the UI thread.
pub fn transcribe(samples: &[i16]) -> Result<String, String> {
    if samples.len() < (RATE / 4) as usize {
        return Err("Gravação curta demais".into());
    }
    let dir = transcriber_dir().ok_or(
        "Não achei a pasta transcriber (defina RECETTAS_TRANSCRIBER)".to_string(),
    )?;
    let python = dir.join(".venv").join("Scripts").join("python.exe");
    if !python.exists() {
        return Err(format!("Python do worker não encontrado: {}", python.display()));
    }
    let wav = std::env::temp_dir().join(format!("recettas_tray_{}.wav", std::process::id()));
    write_wav(&wav, samples).map_err(|e| format!("Não deu para salvar o áudio: {e}"))?;
    let out = Command::new(&python)
        .arg(dir.join("speech.py"))
        .arg("hear")
        .arg(&wav)
        .current_dir(&dir)
        .env("PYTHONIOENCODING", "utf-8")
        .env("PYTHONUTF8", "1")
        .creation_flags(CREATE_NO_WINDOW)
        .output();
    let _ = std::fs::remove_file(&wav);
    let out = out.map_err(|e| format!("Não deu para rodar o Parakeet: {e}"))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        let last = err.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("erro");
        return Err(format!("Parakeet: {last}"));
    }
    let text = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if text.is_empty() {
        Err("Não entendi nada no áudio".into())
    } else {
        Ok(text)
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn wav_header() {
        let p = std::env::temp_dir().join("recettas_tray_test.wav");
        super::write_wav(&p, &[0, 1, -1, i16::MAX]).unwrap();
        let b = std::fs::read(&p).unwrap();
        let _ = std::fs::remove_file(&p);
        assert_eq!(&b[0..4], b"RIFF");
        assert_eq!(u32::from_le_bytes(b[4..8].try_into().unwrap()), 36 + 8);
        assert_eq!(u32::from_le_bytes(b[24..28].try_into().unwrap()), 16_000);
        assert_eq!(u32::from_le_bytes(b[40..44].try_into().unwrap()), 8);
        assert_eq!(b.len(), 52);
    }
}

#[cfg(test)]
mod live {
    /// RECETTAS_TEST_RAW=<16 kHz s16le file>: run through Parakeet.
    #[test]
    #[ignore]
    fn transcribes_a_file() {
        let path = std::env::var("RECETTAS_TEST_RAW").unwrap();
        let bytes = std::fs::read(path).unwrap();
        let samples: Vec<i16> = bytes.chunks_exact(2).map(|c| i16::from_le_bytes([c[0], c[1]])).collect();
        let text = super::transcribe(&samples).unwrap();
        println!("TRANSCRIPT: {text}");
        assert!(text.to_lowercase().contains("senha"));
    }

    #[test]
    #[ignore]
    fn records_the_microphone() {
        let rec = super::start().unwrap();
        std::thread::sleep(std::time::Duration::from_millis(1500));
        let samples = rec.finish().unwrap();
        println!("RECORDED: {} samples", samples.len());
        assert!(samples.len() > 16_000 && samples.len() < 32_000);
    }
}

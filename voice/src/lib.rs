//! Turns a voice note into text, on this phone.

use std::{io::Cursor, path::Path};
use symphonia::core::{
    audio::SampleBuffer, codecs::DecoderOptions, formats::FormatOptions, io::MediaSourceStream, meta::MetadataOptions, probe::Hint,
};
use tinyasr::{DEFAULT_BEAM, Models, SAMPLE_RATE, Transcription};

/// Longer notes are cut here, so that a hostile file cannot fill the memory.
const MAX_SECS: usize = 30 * 60;

#[derive(Debug, PartialEq)]
pub enum Error {
    /// The note is damaged, or not AAC in MP4.
    Audio,
    /// The language file is damaged or for another version.
    Model,
}

/// Empty if no speech was heard.
pub fn write_out(model: &Path, vad: &Path, lang: &str, note: &[u8]) -> Result<String, Error> {
    let pcm = decode(note).ok_or(Error::Audio)?;
    let mut models = Models::load_file(model, vad).map_err(|_| Error::Model)?;
    models.set_threads(std::thread::available_parallelism().map_or(1, |n| n.get().div_ceil(2).min(4)));
    let mut t = Transcription::new(&models, lang, DEFAULT_BEAM).map_err(|_| Error::Model)?;
    t.push(&pcm);
    t.finish();
    let mut text = String::new();
    for w in t.flatten() {
        if !w.join && !text.is_empty() {
            text.push(' ');
        }
        text.push_str(&w.text);
    }
    Ok(text)
}

/// Mono at 16 kHz.
pub fn decode(note: &[u8]) -> Option<Vec<f32>> {
    let from = MediaSourceStream::new(Box::new(Cursor::new(note.to_vec())), Default::default());
    let mut file = symphonia::default::get_probe()
        .format(Hint::new().with_extension("m4a"), from, &FormatOptions::default(), &MetadataOptions::default())
        .ok()?
        .format;
    let track = file.default_track()?;
    let id = track.id;
    let mut decoder = symphonia::default::get_codecs().make(&track.codec_params, &DecoderOptions::default()).ok()?;
    let mut mono = vec![];
    let mut rate = 0;
    while let Ok(p) = file.next_packet() {
        if p.track_id() != id {
            continue;
        }
        let Ok(part) = decoder.decode(&p) else { continue };
        let spec = *part.spec();
        if rate == 0 {
            rate = spec.rate;
        }
        let n = spec.channels.count();
        if spec.rate != rate || n == 0 || !(8_000..=96_000).contains(&rate) {
            return None;
        }
        let mut b = SampleBuffer::<f32>::new(part.capacity() as u64, spec);
        b.copy_interleaved_ref(part);
        mono.extend(b.samples().chunks_exact(n).map(|s| s.iter().sum::<f32>() / n as f32));
        if mono.len() >= MAX_SECS * rate as usize {
            break;
        }
    }
    (!mono.is_empty()).then(|| resample(&mono, rate))
}

/// A windowed sinc, which keeps what 16 kHz cannot hold from folding back as noise.
fn resample(x: &[f32], rate: u32) -> Vec<f32> {
    if rate == SAMPLE_RATE {
        return x.to_vec();
    }
    let step = rate as f64 / SAMPLE_RATE as f64;
    let cut = (1.0 / step).min(1.0);
    let half = (16.0 / cut).ceil();
    let n = (x.len() as f64 / step) as usize;
    // The same few offsets repeat, such as two for 24 kHz.
    let phases = (SAMPLE_RATE / gcd(rate, SAMPLE_RATE)) as usize;
    let taps: Vec<Vec<f32>> = (0..phases)
        .map(|p| {
            let frac = (p as f64 * step).fract();
            let t: Vec<f64> = (-half as i64..=half as i64)
                .map(|k| {
                    let d = k as f64 - frac;
                    let a = std::f64::consts::PI * d * cut;
                    let sinc = if a.abs() < 1e-9 { 1.0 } else { a.sin() / a };
                    let w = (d / (half + 1.0)).clamp(-1.0, 1.0);
                    sinc * (0.5 + 0.5 * (std::f64::consts::PI * w).cos())
                })
                .collect();
            let sum: f64 = t.iter().sum();
            t.iter().map(|v| (v / sum) as f32).collect()
        })
        .collect();
    (0..n)
        .map(|i| {
            let at = (i as u64 * rate as u64 / SAMPLE_RATE as u64) as i64 - half as i64;
            taps[i % phases].iter().enumerate().filter_map(|(k, t)| Some(x.get(usize::try_from(at + k as i64).ok()?)? * t)).sum()
        })
        .collect()
}

fn gcd(a: u32, b: u32) -> u32 {
    if b == 0 { a } else { gcd(b, a % b) }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(hz: f64, rate: u32) -> Vec<f32> {
        (0..rate).map(|i| (i as f64 * hz * std::f64::consts::TAU / rate as f64).sin() as f32).collect()
    }
    fn loud(x: &[f32]) -> f32 {
        let m = &x[x.len() / 4..x.len() * 3 / 4];
        (m.iter().map(|v| v * v).sum::<f32>() / m.len() as f32).sqrt()
    }

    #[test]
    fn keeps_speech_and_drops_what_does_not_fit() {
        for rate in [24_000, 44_100, 48_000] {
            let low = resample(&tone(1_000.0, rate), rate);
            assert!(low.len().abs_diff(16_000) <= 1);
            let want = tone(1_000.0, 16_000);
            let off = low[2_000..14_000].iter().zip(&want[2_000..]).map(|(a, b)| (a - b).abs()).fold(0.0, f32::max);
            assert!(off < 0.01, "{rate}: {off}");
            assert!(loud(&resample(&tone(10_500.0, rate), rate)) < 0.01);
        }
    }

    #[test]
    fn refuses_rubbish() {
        assert_eq!(decode(b"not a voice note"), None);
        assert_eq!(decode(&[]), None);
    }
}

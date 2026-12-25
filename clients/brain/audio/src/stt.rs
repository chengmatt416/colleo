//! Speech-to-text backends: loopback-only `whisper-local`, OpenAI/compatible, DeepSeek, Gemini, and fake.
//! Port of `src/colleo/audio/stt.py`.

use std::io::Cursor;

use colleo_config::{Config, is_loopback, split_spec};
use reqwest::multipart::{Form, Part};
use url::Url;

pub fn pcm16_to_wav(pcm: &[u8], rate: u32) -> Result<Vec<u8>, String> {
    let mut buf = Vec::with_capacity(pcm.len() + 44);
    let spec = hound::WavSpec {
        channels: 1,
        sample_rate: rate,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    {
        let mut w = hound::WavWriter::new(Cursor::new(&mut buf), spec).map_err(|e| e.to_string())?;
        for c in pcm.as_chunks::<2>().0 {
            w.write_sample(i16::from_le_bytes(*c)).map_err(|e| e.to_string())?;
        }
        w.finalize().map_err(|e| e.to_string())?;
    }
    Ok(buf)
}

/// Strictly validate loopback-only URL for `whisper-local` (refuses proxies, non-loopback hosts).
pub fn loopback_url(raw: &str) -> Result<String, String> {
    let u = Url::parse(raw).map_err(|_| "whisper-local URL is invalid".to_string())?;
    if !matches!(u.scheme(), "http" | "https") {
        return Err("whisper-local URL must be http:// or https://".into());
    }
    if !u.username().is_empty() || u.password().is_some() {
        return Err("whisper-local URL must not contain credentials".into());
    }
    let Some(host) = u.host_str() else {
        return Err("whisper-local URL missing host".into());
    };
    if !is_loopback(Some(host)) {
        return Err("whisper-local refuses non-loopback hosts".into());
    }
    Ok(raw.trim_end_matches('/').to_string())
}

pub async fn transcribe(spec: &str, cfg: &Config, pcm: &[u8], rate: u32) -> Result<String, String> {
    let (vendor, model) = split_spec(spec);
    match vendor.as_str() {
        "fake" => Ok(model),
        "off" => Err("push to talk is off: pick a local or hosted speech model".into()),
        "whisper-local" => {
            let base = loopback_url(&cfg.base_url_unchecked("whisper-local"))?;
            let wav = pcm16_to_wav(pcm, rate)?;
            let mut form = Form::new()
                .part(
                    "file",
                    Part::bytes(wav).file_name("clip.wav").mime_str("audio/wav").unwrap(),
                )
                .text("model", if model.is_empty() { "whisper-1".into() } else { model });
            if !cfg.stt_language.is_empty() {
                form = form.text("language", cfg.stt_language.clone());
            }
            let client = reqwest::Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .map_err(|e| e.to_string())?;
            let resp = client
                .post(format!("{base}/audio/transcriptions"))
                .multipart(form)
                .send()
                .await
                .map_err(|e| format!("whisper-local failed: {e}"))?;
            if !resp.status().is_success() {
                return Err(format!("whisper-local returned HTTP {}", resp.status()));
            }
            let json: serde_json::Value = resp.json().await.map_err(|e| e.to_string())?;
            Ok(json["text"].as_str().unwrap_or("").trim().to_string())
        }
        "openai" | "openai-compatible" | "groq" => {
            let key_vendor = if vendor == "groq" { "groq" } else { "openai" };
            let key = cfg
                .api_key(key_vendor)
                .ok_or_else(|| format!("missing API key for {vendor}"))?;
            let base = cfg.base_url(&vendor).map_err(|e| e.to_string())?;
            let wav = pcm16_to_wav(pcm, rate)?;
            let mut form = Form::new()
                .part(
                    "file",
                    Part::bytes(wav).file_name("clip.wav").mime_str("audio/wav").unwrap(),
                )
                .text(
                    "model",
                    if model.is_empty() {
                        "gpt-4o-mini-transcribe".into()
                    } else {
                        model
                    },
                );
            if !cfg.stt_language.is_empty() {
                form = form.text("language", cfg.stt_language.clone());
            }
            let client = reqwest::Client::new();
            let resp = client
                .post(format!("{base}/audio/transcriptions"))
                .bearer_auth(key)
                .multipart(form)
                .send()
                .await
                .map_err(|e| format!("{vendor} STT failed: {e}"))?;
            if !resp.status().is_success() {
                return Err(format!("{vendor} STT returned HTTP {}", resp.status()));
            }
            let json: serde_json::Value = resp.json().await.map_err(|e| e.to_string())?;
            Ok(json["text"].as_str().unwrap_or("").trim().to_string())
        }
        other => Err(format!("STT backend {other:?} is not yet configured on this platform")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whisper_local_rejects_non_loopback() {
        assert!(loopback_url("http://127.0.0.1:8178/v1").is_ok());
        assert!(loopback_url("http://[::1]:8178/v1").is_ok());
        assert!(loopback_url("http://example.com:8178/v1").is_err());
        assert!(loopback_url("http://user:pw@127.0.0.1:8178/v1").is_err());
        let wav = pcm16_to_wav(&[0u8; 320], 16_000).unwrap();
        assert_eq!(&wav[..4], b"RIFF");
    }
}

//! Egress policy: which providers, deciders, and STT backends stay local or are allowed.
//! Port of `src/colleo/safety/egress.py`.

use url::Url;

use crate::config::{Config, is_loopback, split_spec};

pub const OFFLINE_DECIDERS: &[&str] = &["local", "heuristic", "none", "fake"];
pub const OFFLINE_PROVIDERS: &[&str] = &["fake"];
pub const SELF_HOSTED: &[&str] = &["openai-compatible", "ollama", "lmstudio", "vllm", "nemotron"];
pub const OFFLINE_STT: &[&str] = &["fake", "off"];
pub const LOCAL_STT_PREFIXES: &[&str] = &["whisper-local", "apple", "parakeet", "canary", "whisper"];

fn loopback_server(cfg: &Config, vendor: &str) -> bool {
    let Ok(mut url) = cfg.base_url(vendor) else {
        return false;
    };
    if url.is_empty() && vendor == "nemotron" {
        url = "http://127.0.0.1:8000/v1".into();
    }
    Url::parse(&url).ok().is_some_and(|u| is_loopback(u.host_str()))
}

pub fn is_local(kind: &str, spec: &str, cfg: &Config) -> bool {
    let (vendor, rest) = split_spec(spec);
    if kind == "decider" {
        if OFFLINE_DECIDERS.contains(&vendor.as_str()) {
            return true;
        }
        if vendor == "structured" {
            return !rest.is_empty() && is_local("provider", &rest, cfg);
        }
        return SELF_HOSTED.contains(&vendor.as_str()) && loopback_server(cfg, &vendor);
    }
    if OFFLINE_PROVIDERS.contains(&vendor.as_str()) {
        return true;
    }
    SELF_HOSTED.contains(&vendor.as_str()) && loopback_server(cfg, &vendor)
}

pub fn stt_is_local(spec: &str, cfg: &Config) -> bool {
    let (vendor, _) = split_spec(spec);
    if OFFLINE_STT.contains(&vendor.as_str()) || LOCAL_STT_PREFIXES.contains(&vendor.as_str()) {
        return true;
    }
    vendor == "openai-compatible" && loopback_server(cfg, &vendor)
}

pub fn keep_local(cfg: &mut Config) -> Vec<String> {
    if !is_local("provider", &cfg.provider, cfg) {
        return Vec::new();
    }
    let why = format!("your model {} runs on this computer", cfg.provider);
    keep_unnamed_local(cfg, &why, "Settings > Voice, or --stt parakeet:v3")
}

pub fn keep_unnamed_local(cfg: &mut Config, why: &str, voice_hint: &str) -> Vec<String> {
    let mut notes = Vec::new();
    if !cfg.named.contains("decider") && !is_local("decider", &cfg.decider, cfg) {
        notes.push(format!(
            "{why}, so the safety check uses the offline 'local' checker instead of {}",
            cfg.decider
        ));
        cfg.decider = "local".into();
    }
    if !cfg.named.contains("stt") && !stt_is_local(&cfg.stt, cfg) {
        notes.push(format!(
            "{why}, so push to talk does not send your voice to {}: pick a speech model on this computer ({voice_hint})",
            cfg.stt
        ));
        cfg.stt = "off".into();
    }
    notes
}

fn same_spec(spec: &str, allowed: &str) -> bool {
    if allowed.trim() == "*" {
        return true;
    }
    let (v, r) = split_spec(spec);
    let (av, ar) = split_spec(allowed);
    if av.is_empty() || v != av {
        return false;
    }
    ar.is_empty() || r == ar
}

pub fn check(kind: &str, spec: &str, cfg: &Config) -> Result<String, String> {
    let s = spec.trim();
    if s.is_empty() || s.len() > 256 {
        return Err(format!("invalid {kind}"));
    }
    let mut allowed: Vec<&str> = Vec::new();
    match kind {
        "decider" => {
            allowed.push(&cfg.decider);
            allowed.extend(cfg.allowed_deciders.iter().map(String::as_str));
        }
        "live provider" => {
            allowed.push(&cfg.live_provider);
            allowed.extend(cfg.allowed_providers.iter().map(String::as_str));
        }
        _ => {
            allowed.push(&cfg.provider);
            allowed.extend(cfg.allowed_providers.iter().map(String::as_str));
        }
    }
    if allowed.iter().any(|a| !a.trim().is_empty() && same_spec(s, a)) || is_local(kind, s, cfg) {
        return Ok(s.to_string());
    }
    let setting = if kind == "decider" {
        "allowed_deciders"
    } else {
        "allowed_providers"
    };
    Err(format!(
        "{kind} {s:?} is not allowed (add it to {setting} in your config) or use a local backend"
    ))
}

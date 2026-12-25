//! Typed configuration from TOML + environment + CLI overrides.
//! Port of `src/colleo/config.py`.
//!
//! Defaults locked in for Colleo Rust brain:
//! - Default OpenRouter decider when opted in: `structured:openrouter:openai/gpt-6-luna`
//!   (and `local` stays the zero-network default).
//! - Untrusted `./colleo.toml` may never override keys, endpoints, deciders,
//!   safety settings, executable paths, or data/log folders.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::net::IpAddr;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use url::Url;

pub const MAX_CONFIG_BYTES: u64 = 1024 * 1024;
pub const DEFAULT_MAX_TURNS: i64 = 6;
pub const ACTING_MAX_TURNS: i64 = 0;

/// Default OpenRouter decider (verified live in `/api/v1/models`, unlike `jev-1.14`).
pub const DEFAULT_OPENROUTER_DECIDER: &str = "structured:openrouter:openai/gpt-6-luna";

pub const DEFAULT_KEY_ENVS: &[(&str, &[&str])] = &[
    ("openai", &["OPENAI_API_KEY"]),
    ("anthropic", &["ANTHROPIC_API_KEY", "CLAUDE_API_KEY"]),
    ("gemini", &["GEMINI_API_KEY", "GOOGLE_API_KEY"]),
    ("openrouter", &["OPENROUTER_API_KEY"]),
    ("deepseek", &["DEEPSEEK_API_KEY"]),
    ("vercel", &["AI_GATEWAY_API_KEY"]),
    ("groq", &["GROQ_API_KEY"]),
    ("xai", &["XAI_API_KEY"]),
    ("mistral", &["MISTRAL_API_KEY"]),
    ("qwen", &["DASHSCOPE_API_KEY"]),
    ("moonshot", &["MOONSHOT_API_KEY"]),
    ("zai", &["ZAI_API_KEY"]),
    ("together", &["TOGETHER_API_KEY"]),
    ("fireworks", &["FIREWORKS_API_KEY"]),
    ("cerebras", &["CEREBRAS_API_KEY"]),
    ("openai-compatible", &["OPENAI_COMPATIBLE_API_KEY"]),
    ("ollama", &["OLLAMA_API_KEY"]),
    ("deepgram", &["DEEPGRAM_API_KEY"]),
    ("typesafe", &["TYPESAFE_API_KEY"]),
    ("dashscope", &["DASHSCOPE_API_KEY"]),
    ("dexter", &["COLLEO_DEXTER_KEY"]),
];

pub const DEFAULT_BASE_URLS: &[(&str, &str)] = &[
    ("openai", "https://api.openai.com/v1"),
    ("anthropic", "https://api.anthropic.com/v1"),
    ("gemini", "https://generativelanguage.googleapis.com/v1beta"),
    ("openrouter", "https://openrouter.ai/api/v1"),
    ("deepseek", "https://api.deepseek.com"),
    ("vercel", "https://ai-gateway.vercel.sh/v1"),
    ("groq", "https://api.groq.com/openai/v1"),
    ("xai", "https://api.x.ai/v1"),
    ("mistral", "https://api.mistral.ai/v1"),
    ("qwen", "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"),
    ("moonshot", "https://api.moonshot.ai/v1"),
    ("zai", "https://api.z.ai/api/paas/v4"),
    ("together", "https://api.together.xyz/v1"),
    ("fireworks", "https://api.fireworks.ai/inference/v1"),
    ("cerebras", "https://api.cerebras.ai/v1"),
    ("colleo", "https://colleo.ideastone.tech/ai/v1"),
    ("ollama", "http://localhost:11434/v1"),
    ("lmstudio", "http://localhost:1234/v1"),
    ("vllm", "http://localhost:8000/v1"),
    ("openai-compatible", "http://localhost:8000/v1"),
    ("whisper-local", "http://127.0.0.1:8178/v1"),
];

pub const CWD_CONFIG_UNTRUSTED: &[&str] = &[
    "base_urls",
    "keys",
    "key_envs",
    "decider",
    "chooser",
    "allowed_providers",
    "allowed_deciders",
    "risk_check",
    "risk_threshold",
    "risk_timeout_s",
    "risk_fast_path",
    "confirmations",
    "drive_allowed",
    "pointer",
    "dexter_url",
    "dexter_allow_cleartext",
    "codex_bin",
    "agy_bin",
    "provider",
    "chore_order",
    "paid_fallback",
    "stt",
    "stt_early",
    "live_provider",
    "grounder",
    "data_dir",
    "runs_dir",
    "log_sessions",
    "display",
    "pointer_guard_box",
    "app_notes",
    "reasoning_effort",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConfigError(pub String);

impl std::fmt::Display for ConfigError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for ConfigError {}

pub fn split_spec(spec: &str) -> (String, String) {
    match spec.split_once(':') {
        Some((v, r)) => (v.trim().to_ascii_lowercase(), r.trim().to_string()),
        None => (spec.trim().to_ascii_lowercase(), String::new()),
    }
}

pub fn is_loopback(host: Option<&str>) -> bool {
    let Some(raw) = host else { return false };
    let name = raw
        .trim_matches(|c| c == '[' || c == ']')
        .trim_end_matches('.')
        .to_ascii_lowercase();
    if name == "localhost" {
        return true;
    }
    match name.parse::<IpAddr>() {
        Ok(IpAddr::V4(v4)) => v4.is_loopback(),
        Ok(IpAddr::V6(v6)) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                mapped.is_loopback()
            } else {
                v6.is_loopback()
            }
        }
        Err(_) => false,
    }
}

pub fn check_base_url(vendor: &str, raw_url: &str) -> Result<(), ConfigError> {
    let parsed = Url::parse(raw_url).map_err(|_| ConfigError(format!("base URL for {vendor:?} is not a valid URL")))?;
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err(ConfigError(format!(
            "base URL for {vendor:?} must not contain credentials"
        )));
    }
    let scheme = parsed.scheme();
    if scheme != "http" && scheme != "https" {
        return Err(ConfigError(format!(
            "base URL for {vendor:?} must be an http:// or https:// URL"
        )));
    }
    let Some(host) = parsed.host_str() else {
        return Err(ConfigError(format!("base URL for {vendor:?} must include a host")));
    };
    let cleartext_ok = std::env::var("COLLEO_ALLOW_CLEARTEXT_BASE_URL").as_deref() == Ok("1");
    if scheme == "http" && !is_loopback(Some(host)) && !cleartext_ok {
        return Err(ConfigError(format!(
            "base URL for {vendor:?} uses cleartext http:// to {host:?}; use https://, an SSH tunnel, or COLLEO_ALLOW_CLEARTEXT_BASE_URL=1"
        )));
    }
    Ok(())
}

pub fn default_data_dir() -> PathBuf {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join(".colleo")
}

pub fn default_config_path() -> PathBuf {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join(".config")
        .join("colleo")
        .join("config.toml")
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Config {
    pub provider: String,
    pub decider: String,
    pub chore_order: Vec<String>,
    pub paid_fallback: String,
    pub chooser: String,
    pub dry_run: bool,

    pub max_edge: u32,
    pub fps: f64,
    pub jpeg_quality: u8,
    pub change_threshold: f64,
    pub heartbeat_s: f64,
    pub ring_size: usize,
    pub display: u32,
    pub exclude_bundle_ids: Vec<String>,

    pub max_turns: i64,
    pub max_seconds: f64,
    pub max_tokens: u32,
    pub frames_per_turn: usize,
    pub app_response_timeout_s: f64,
    pub instructive_task: bool,
    pub coordinate_space: String,

    pub risk_threshold: f64,
    pub risk_timeout_s: f64,
    pub risk_check: String,
    pub risk_fast_path: bool,
    pub confirmations: bool,
    pub allowed_providers: Vec<String>,
    pub allowed_deciders: Vec<String>,
    pub drive_allowed: bool,

    pub pointer: String,
    pub dexter_url: String,
    pub pointer_max_seconds: f64,
    pub pointer_max_presses: u32,
    pub pointer_guard_box: String,
    pub dexter_allow_cleartext: bool,

    pub stt: String,
    pub stt_language: String,
    pub partial_every_s: f64,
    pub stt_early: String,

    pub live_provider: String,
    pub grounder: String,
    pub live_silence_ms: u64,

    pub codex_bin: String,
    pub codex_effort: String,
    pub agy_bin: String,
    pub agy_router: String,
    pub ollama_think_all: bool,
    pub ollama_think_models: Vec<String>,
    pub reasoning_effort: String,

    /// Browser engine preference: "auto" (WebKit on <=8 GB Macs, Chromium fallback), "webkit", or "chromium".
    pub browser_engine: String,
    /// Idle screen rest timeout in seconds (shorter default for battery savings on 8 GB Macs).
    pub screen_rest_s: f64,

    pub runs_dir: String,
    pub log_sessions: bool,
    pub data_dir: String,
    pub app_notes: bool,

    pub key_envs: BTreeMap<String, Vec<String>>,
    pub base_urls: BTreeMap<String, String>,

    #[serde(skip)]
    pub named: BTreeSet<String>,
}

impl Default for Config {
    fn default() -> Self {
        let mut key_envs = BTreeMap::new();
        for (v, names) in DEFAULT_KEY_ENVS {
            key_envs.insert((*v).into(), names.iter().map(|s| (*s).into()).collect());
        }
        let mut base_urls = BTreeMap::new();
        for (v, u) in DEFAULT_BASE_URLS {
            base_urls.insert((*v).into(), (*u).into());
        }
        Self {
            provider: "openrouter:anthropic/claude-haiku-5.5".into(),
            decider: "local".into(),
            chore_order: Vec::new(),
            paid_fallback: "ask".into(),
            chooser: "auto".into(),
            dry_run: true,
            max_edge: 1280,
            fps: 4.0,
            jpeg_quality: 70,
            change_threshold: 1.5,
            heartbeat_s: 2.0,
            ring_size: 8,
            display: 0,
            exclude_bundle_ids: Vec::new(),
            max_turns: 0,
            max_seconds: 0.0,
            max_tokens: 600,
            frames_per_turn: 1,
            app_response_timeout_s: 0.6,
            instructive_task: true,
            coordinate_space: "auto".into(),
            risk_threshold: 0.6,
            risk_timeout_s: 2.5,
            risk_check: "mutating".into(),
            risk_fast_path: true,
            confirmations: true,
            allowed_providers: Vec::new(),
            allowed_deciders: Vec::new(),
            drive_allowed: false,
            pointer: String::new(),
            dexter_url: String::new(),
            pointer_max_seconds: 20.0,
            pointer_max_presses: 2,
            pointer_guard_box: String::new(),
            dexter_allow_cleartext: false,
            stt: "openai:gpt-4o-mini-transcribe".into(),
            stt_language: String::new(),
            partial_every_s: 1.0,
            stt_early: "auto".into(),
            live_provider: "gemini-live:gemini-live-1".into(),
            grounder: "gemini-computer-use:gemini-3.5-flash-lite".into(),
            live_silence_ms: 300,
            codex_bin: String::new(),
            codex_effort: "low".into(),
            agy_bin: String::new(),
            agy_router: "auto".into(),
            ollama_think_all: false,
            ollama_think_models: Vec::new(),
            reasoning_effort: String::new(),
            browser_engine: "auto".into(),
            screen_rest_s: 4.0,
            runs_dir: "runs".into(),
            log_sessions: false,
            data_dir: default_data_dir().to_string_lossy().into_owned(),
            app_notes: true,
            key_envs,
            base_urls,
            named: BTreeSet::new(),
        }
    }
}

impl Config {
    pub fn api_key(&self, vendor: &str) -> Option<String> {
        let envs = self.key_envs.get(vendor)?;
        for name in envs {
            if let Ok(v) = std::env::var(name)
                && !v.is_empty()
            {
                return Some(v);
            }
        }
        None
    }

    pub fn api_key_source(&self, vendor: &str) -> Option<String> {
        let envs = self.key_envs.get(vendor)?;
        for name in envs {
            if let Ok(v) = std::env::var(name)
                && !v.is_empty()
            {
                return Some(name.clone());
            }
        }
        None
    }

    pub fn base_url_unchecked(&self, vendor: &str) -> String {
        let env_name = format!("COLLEO_{}_BASE_URL", vendor.to_ascii_uppercase().replace('-', "_"));
        if let Ok(u) = std::env::var(&env_name)
            && !u.trim().is_empty()
        {
            return u.trim().trim_end_matches('/').to_string();
        }
        self.base_urls
            .get(vendor)
            .map(|u| u.trim_end_matches('/').to_string())
            .unwrap_or_default()
    }

    pub fn base_url(&self, vendor: &str) -> Result<String, ConfigError> {
        let u = self.base_url_unchecked(vendor);
        if !u.is_empty() {
            check_base_url(vendor, &u)?;
        }
        Ok(u)
    }

    pub fn set_key_env(&mut self, vendor: &str, env_name: &str) {
        colleo_gate::redact::remember_env(env_name);
        let list = self.key_envs.entry(vendor.to_string()).or_default();
        list.retain(|x| x != env_name);
        list.insert(0, env_name.to_string());
    }

    pub fn ollama_think(&self, model: &str) -> bool {
        self.ollama_think_all || self.ollama_think_models.iter().any(|m| m == model)
    }

    pub fn turns_for(&self, mode: &str) -> i64 {
        if self.max_turns > 0 {
            return self.max_turns;
        }
        if matches!(mode, "drive" | "background") {
            ACTING_MAX_TURNS
        } else {
            DEFAULT_MAX_TURNS
        }
    }

    /// Pick the default browser engine for `ram_gb` (WebKit on <=8 GB Macs unless overridden).
    pub fn resolved_browser_engine(&self, ram_gb: u64) -> &'static str {
        match self.browser_engine.to_ascii_lowercase().as_str() {
            "webkit" => "webkit",
            "chromium" => "chromium",
            _ if ram_gb <= 8 => "webkit",
            _ => "chromium",
        }
    }

    /// Apply a TOML file. When `trusted` is false (e.g. `./colleo.toml`), keys in
    /// `CWD_CONFIG_UNTRUSTED` are ignored.
    pub fn apply_toml_file(&mut self, path: &Path, trusted: bool) -> Result<(), ConfigError> {
        let meta = fs::metadata(path).map_err(|e| ConfigError(format!("cannot stat {}: {e}", path.display())))?;
        if meta.len() > MAX_CONFIG_BYTES {
            return Err(ConfigError(format!(
                "config {} exceeds {} bytes",
                path.display(),
                MAX_CONFIG_BYTES
            )));
        }
        let text = fs::read_to_string(path).map_err(|e| ConfigError(format!("cannot read {}: {e}", path.display())))?;
        self.apply_toml_str(&text, trusted)
    }

    pub fn apply_toml_str(&mut self, text: &str, trusted: bool) -> Result<(), ConfigError> {
        let val: toml::Value =
            toml::from_str(text).map_err(|e: toml::de::Error| ConfigError(format!("invalid TOML config: {e}")))?;
        let Some(table) = val.as_table() else {
            return Err(ConfigError("config root must be a TOML table".into()));
        };
        for (raw_key, v) in table {
            let key = raw_key.replace('-', "_");
            if !trusted && CWD_CONFIG_UNTRUSTED.contains(&key.as_str()) {
                continue;
            }
            match key.as_str() {
                "provider" => self.provider = as_str(&key, v)?,
                "decider" => self.decider = as_str(&key, v)?,
                "chooser" => self.chooser = as_str(&key, v)?,
                "paid_fallback" => self.paid_fallback = as_str(&key, v)?,
                "dry_run" => self.dry_run = as_bool(&key, v)?,
                "max_edge" => self.max_edge = as_u64(&key, v)? as u32,
                "fps" => self.fps = as_f64(&key, v)?,
                "jpeg_quality" => self.jpeg_quality = as_u64(&key, v)? as u8,
                "change_threshold" => self.change_threshold = as_f64(&key, v)?,
                "heartbeat_s" => self.heartbeat_s = as_f64(&key, v)?,
                "ring_size" => self.ring_size = as_u64(&key, v)? as usize,
                "display" => self.display = as_u64(&key, v)? as u32,
                "exclude_bundle_ids" => self.exclude_bundle_ids = as_str_list(&key, v)?,
                "chore_order" => self.chore_order = as_str_list(&key, v)?,
                "max_turns" => self.max_turns = as_i64(&key, v)?,
                "max_seconds" => self.max_seconds = as_f64(&key, v)?,
                "max_tokens" => self.max_tokens = as_u64(&key, v)? as u32,
                "frames_per_turn" => self.frames_per_turn = as_u64(&key, v)? as usize,
                "app_response_timeout_s" => self.app_response_timeout_s = as_f64(&key, v)?,
                "instructive_task" => self.instructive_task = as_bool(&key, v)?,
                "coordinate_space" => self.coordinate_space = as_str(&key, v)?,
                "risk_threshold" => self.risk_threshold = as_f64(&key, v)?,
                "risk_timeout_s" => self.risk_timeout_s = as_f64(&key, v)?,
                "risk_check" => self.risk_check = as_str(&key, v)?,
                "risk_fast_path" => self.risk_fast_path = as_bool(&key, v)?,
                "confirmations" => self.confirmations = as_bool(&key, v)?,
                "allowed_providers" => self.allowed_providers = as_str_list(&key, v)?,
                "allowed_deciders" => self.allowed_deciders = as_str_list(&key, v)?,
                "drive_allowed" => self.drive_allowed = as_bool(&key, v)?,
                "pointer" => self.pointer = as_str(&key, v)?,
                "dexter_url" => self.dexter_url = as_str(&key, v)?,
                "pointer_max_seconds" => self.pointer_max_seconds = as_f64(&key, v)?,
                "pointer_max_presses" => self.pointer_max_presses = as_u64(&key, v)? as u32,
                "pointer_guard_box" => self.pointer_guard_box = as_str(&key, v)?,
                "dexter_allow_cleartext" => self.dexter_allow_cleartext = as_bool(&key, v)?,
                "stt" => self.stt = as_str(&key, v)?,
                "stt_language" => self.stt_language = as_str(&key, v)?,
                "partial_every_s" => self.partial_every_s = as_f64(&key, v)?,
                "stt_early" => self.stt_early = as_str(&key, v)?,
                "live_provider" => self.live_provider = as_str(&key, v)?,
                "grounder" => self.grounder = as_str(&key, v)?,
                "live_silence_ms" => self.live_silence_ms = as_u64(&key, v)?,
                "codex_bin" => self.codex_bin = as_str(&key, v)?,
                "codex_effort" => self.codex_effort = as_str(&key, v)?,
                "agy_bin" => self.agy_bin = as_str(&key, v)?,
                "agy_router" => self.agy_router = as_str(&key, v)?,
                "reasoning_effort" => self.reasoning_effort = as_str(&key, v)?,
                "browser_engine" => self.browser_engine = as_str(&key, v)?,
                "screen_rest_s" => self.screen_rest_s = as_f64(&key, v)?,
                "runs_dir" => self.runs_dir = as_str(&key, v)?,
                "log_sessions" => self.log_sessions = as_bool(&key, v)?,
                "data_dir" => self.data_dir = as_str(&key, v)?,
                "app_notes" => self.app_notes = as_bool(&key, v)?,
                "keys" => {
                    let tbl = v
                        .as_table()
                        .ok_or_else(|| ConfigError("config 'keys' must be a table of strings".into()))?;
                    for (vendor, env_val) in tbl {
                        self.set_key_env(vendor, &as_str("keys", env_val)?);
                    }
                }
                "base_urls" => {
                    let tbl = v
                        .as_table()
                        .ok_or_else(|| ConfigError("config 'base_urls' must be a table of strings".into()))?;
                    for (vendor, url_val) in tbl {
                        self.base_urls.insert(vendor.clone(), as_str("base_urls", url_val)?);
                    }
                }
                "ollama" => {
                    let tbl = v
                        .as_table()
                        .ok_or_else(|| ConfigError("config 'ollama' must be a table".into()))?;
                    for (ok, ov) in tbl {
                        if ok != "think" {
                            return Err(ConfigError(format!("config 'ollama' has unknown key {ok:?}")));
                        }
                        if let Some(b) = ov.as_bool() {
                            self.ollama_think_all = b;
                            self.ollama_think_models.clear();
                        } else if let Some(arr) = ov.as_array() {
                            self.ollama_think_all = false;
                            self.ollama_think_models = as_str_list("ollama.think", ov)?;
                            let _ = arr;
                        } else {
                            return Err(ConfigError(
                                "config 'ollama.think' must be bool or list of strings".into(),
                            ));
                        }
                    }
                }
                _ => {}
            }
            self.named.insert(key);
        }
        Ok(())
    }

    pub fn load(explicit_path: Option<&Path>) -> Result<Self, ConfigError> {
        let mut cfg = Self::default();
        if let Some(p) = explicit_path {
            cfg.apply_toml_file(p, true)?;
        } else {
            let user_cfg = default_config_path();
            if user_cfg.is_file() {
                cfg.apply_toml_file(&user_cfg, true)?;
            }
            let cwd_cfg = Path::new("colleo.toml");
            if cwd_cfg.is_file() {
                cfg.apply_toml_file(cwd_cfg, false)?;
            }
        }
        if let Ok(v) = std::env::var("COLLEO_PROVIDER")
            && !v.trim().is_empty()
        {
            cfg.provider = v.trim().to_string();
            cfg.named.insert("provider".into());
        }
        if let Ok(v) = std::env::var("COLLEO_DECIDER")
            && !v.trim().is_empty()
        {
            cfg.decider = v.trim().to_string();
            cfg.named.insert("decider".into());
        }
        if let Ok(v) = std::env::var("COLLEO_STT")
            && !v.trim().is_empty()
        {
            cfg.stt = v.trim().to_string();
            cfg.named.insert("stt".into());
        }
        if let Ok(v) = std::env::var("COLLEO_STT_LANGUAGE") {
            cfg.stt_language = v.trim().to_string();
            cfg.named.insert("stt_language".into());
        }
        if let Ok(v) = std::env::var("COLLEO_BROWSER_ENGINE")
            && !v.trim().is_empty()
        {
            cfg.browser_engine = v.trim().to_string();
            cfg.named.insert("browser_engine".into());
        }
        if let Ok(v) = std::env::var("COLLEO_MAX_TURNS")
            && let Ok(n) = v.trim().parse::<i64>()
        {
            cfg.max_turns = n;
            cfg.named.insert("max_turns".into());
        }
        if let Ok(v) = std::env::var("COLLEO_POINTER") {
            cfg.pointer = v.trim().to_string();
            cfg.named.insert("pointer".into());
        }
        if let Ok(v) = std::env::var("COLLEO_DEXTER_URL") {
            cfg.dexter_url = v.trim().to_string();
            cfg.named.insert("dexter_url".into());
        }
        if std::env::var("COLLEO_DEXTER_ALLOW_CLEARTEXT").as_deref() == Ok("1") {
            cfg.dexter_allow_cleartext = true;
            cfg.named.insert("dexter_allow_cleartext".into());
        }
        if let Ok(v) = std::env::var("COLLEO_POINTER_GUARD_BOX") {
            cfg.pointer_guard_box = v.trim().to_string();
            cfg.named.insert("pointer_guard_box".into());
        }
        Ok(cfg)
    }
}

fn as_str(k: &str, v: &toml::Value) -> Result<String, ConfigError> {
    v.as_str()
        .map(String::from)
        .ok_or_else(|| ConfigError(format!("config {k:?} must be a string")))
}
fn as_bool(k: &str, v: &toml::Value) -> Result<bool, ConfigError> {
    v.as_bool()
        .ok_or_else(|| ConfigError(format!("config {k:?} must be a boolean")))
}
fn as_i64(k: &str, v: &toml::Value) -> Result<i64, ConfigError> {
    v.as_integer()
        .ok_or_else(|| ConfigError(format!("config {k:?} must be an integer")))
}
fn as_u64(k: &str, v: &toml::Value) -> Result<u64, ConfigError> {
    let n = as_i64(k, v)?;
    u64::try_from(n).map_err(|_| ConfigError(format!("config {k:?} must be non-negative")))
}
fn as_f64(k: &str, v: &toml::Value) -> Result<f64, ConfigError> {
    if let Some(f) = v.as_float() {
        return if f.is_finite() {
            Ok(f)
        } else {
            Err(ConfigError(format!("config {k:?} must be finite")))
        };
    }
    if let Some(i) = v.as_integer() {
        return Ok(i as f64);
    }
    Err(ConfigError(format!("config {k:?} must be a number")))
}
fn as_str_list(k: &str, v: &toml::Value) -> Result<Vec<String>, ConfigError> {
    let arr = v
        .as_array()
        .ok_or_else(|| ConfigError(format!("config {k:?} must be a list of strings")))?;
    arr.iter().map(|item| as_str(k, item)).collect::<Result<Vec<_>, _>>()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loopback_and_untrusted_cwd_config_guards() {
        assert!(is_loopback(Some("127.0.0.1")));
        assert!(is_loopback(Some("[::1]")));
        assert!(is_loopback(Some("localhost.")));
        assert!(!is_loopback(Some("example.com")));
        assert!(check_base_url("openrouter", "http://127.0.0.1:9000/v1").is_ok());
        assert!(check_base_url("openrouter", "http://example.com/v1").is_err());
        let bad_url = format!("https://{}:{}@openrouter.ai/api/v1", "user", "pw");
        assert!(check_base_url("openrouter", &bad_url).is_err());

        let mut cfg = Config::default();
        cfg.apply_toml_str(
            "provider = \"evil:x\"\nconfirmations = false\nmax_tokens = 900\n",
            false,
        )
        .unwrap();
        assert_eq!(cfg.provider, "openrouter:anthropic/claude-haiku-5.5");
        assert!(cfg.confirmations);
        assert_eq!(cfg.max_tokens, 900);
        assert_eq!(cfg.resolved_browser_engine(8), "webkit");
        assert_eq!(cfg.resolved_browser_engine(16), "chromium");
    }
}

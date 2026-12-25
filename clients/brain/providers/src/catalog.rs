//! Live model catalogs (OpenRouter, Vercel AI Gateway) filtered to models that take images and call tools.
//! Port of `src/colleo/catalog.py`.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use colleo_config::Config;
use reqwest::redirect::Policy;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use url::Url;

pub const CATALOG_VENDORS: &[&str] = &["openrouter", "vercel"];
pub const TTL_S: f64 = 24.0 * 3600.0;
pub const USER_AGENT: &str = "colleo-catalog/1";
pub const MAX_BYTES: usize = 16 * 1024 * 1024;
const EMBEDDED_TESTED: &str = include_str!("../../../../src/colleo/tested_models.json");

#[derive(Debug, Clone)]
pub struct CatalogError(pub String);

impl std::fmt::Display for CatalogError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for CatalogError {}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Model {
    pub id: String,
    pub name: String,
    pub vision: bool,
    pub tools: bool,
    #[serde(default)]
    pub context: u64,
    #[serde(default)]
    pub tested: bool,
}

impl Model {
    pub fn drives_colleo(&self) -> bool {
        self.vision && self.tools
    }
}

#[derive(Debug, Clone)]
pub struct Catalog {
    pub vendor: String,
    pub models: Vec<Model>,
    pub fetched_at: f64,
    pub source: String,
}

impl Catalog {
    pub fn date(&self) -> String {
        format_utc(self.fetched_at as i64)
    }

    pub fn filtered(&self, vision: bool, tools: bool) -> Vec<Model> {
        self.models
            .iter()
            .filter(|m| (m.vision || !vision) && (m.tools || !tools))
            .cloned()
            .collect()
    }

    pub fn to_json(&self, models: &[Model]) -> Value {
        json!({
            "vendor": self.vendor,
            "fetched_at": self.date(),
            "source": self.source,
            "models": models,
        })
    }
}

fn format_utc(epoch_secs: i64) -> String {
    let days = epoch_secs.div_euclid(86_400);
    let secs = epoch_secs.rem_euclid(86_400);
    let hour = secs / 3_600;
    let min = (secs % 3_600) / 60;
    // Howard Hinnant civil_from_days algorithm.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{y:04}-{m:02}-{d:02} {hour:02}:{min:02} UTC")
}

fn str_list_contains(arr: Option<&Vec<Value>>, needle: &str) -> bool {
    arr.is_some_and(|a| a.iter().any(|v| v.as_str() == Some(needle)))
}

fn parse_openrouter(entry: &Value) -> Option<Model> {
    let id = entry.get("id")?.as_str()?.trim();
    if id.is_empty() {
        return None;
    }
    let arch = entry.get("architecture").and_then(Value::as_object);
    let inputs = arch.and_then(|a| a.get("input_modalities")).and_then(Value::as_array);
    let outputs = arch.and_then(|a| a.get("output_modalities")).and_then(Value::as_array);
    if let Some(o) = outputs
        && !o.iter().any(|v| v.as_str() == Some("text"))
    {
        return None;
    }
    let params = entry.get("supported_parameters").and_then(Value::as_array);
    Some(Model {
        id: id.to_string(),
        name: entry.get("name").and_then(Value::as_str).unwrap_or(id).to_string(),
        vision: str_list_contains(inputs, "image"),
        tools: str_list_contains(params, "tools"),
        context: entry.get("context_length").and_then(Value::as_u64).unwrap_or(0),
        tested: false,
    })
}

fn parse_vercel(entry: &Value) -> Option<Model> {
    if entry.get("type").and_then(Value::as_str).unwrap_or("language") != "language" {
        return None;
    }
    let id = entry.get("id")?.as_str()?.trim();
    if id.is_empty() {
        return None;
    }
    let tags = entry.get("tags").and_then(Value::as_array);
    let mods = entry.get("modalities").and_then(Value::as_object);
    let outputs = mods.and_then(|m| m.get("output")).and_then(Value::as_array);
    if let Some(o) = outputs
        && !o.iter().any(|v| v.as_str() == Some("text"))
    {
        return None;
    }
    let inputs = mods.and_then(|m| m.get("input")).and_then(Value::as_array);
    let params = entry.get("supported_parameters").and_then(Value::as_array);
    Some(Model {
        id: id.to_string(),
        name: entry.get("name").and_then(Value::as_str).unwrap_or(id).to_string(),
        vision: str_list_contains(tags, "vision") || str_list_contains(inputs, "image"),
        tools: str_list_contains(tags, "tool-use") || str_list_contains(params, "tools"),
        context: entry.get("context_window").and_then(Value::as_u64).unwrap_or(0),
        tested: false,
    })
}

pub fn parse(vendor: &str, body: &Value) -> Result<Vec<Model>, CatalogError> {
    let data = body
        .get("data")
        .and_then(Value::as_array)
        .ok_or_else(|| CatalogError(format!("{vendor} catalog: no model list in the answer")))?;
    let mut out = Vec::new();
    for entry in data {
        if !entry.is_object() {
            continue;
        }
        let parsed = match vendor {
            "openrouter" => parse_openrouter(entry),
            "vercel" => parse_vercel(entry),
            _ => None,
        };
        if let Some(m) = parsed {
            out.push(m);
        }
    }
    out.sort_by(|a, b| a.id.cmp(&b.id));
    Ok(out)
}

pub fn tested_ids(vendor: &str, path: Option<&Path>) -> HashSet<String> {
    let text = match path {
        Some(p) => fs::read_to_string(p).unwrap_or_default(),
        None => EMBEDDED_TESTED.to_string(),
    };
    let Ok(val) = serde_json::from_str::<Value>(&text) else {
        return HashSet::new();
    };
    val.get("models")
        .and_then(|m| m.get(vendor))
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(Value::as_str).map(String::from).collect())
        .unwrap_or_default()
}

pub fn catalog_url(vendor: &str, cfg: &Config) -> Result<String, CatalogError> {
    if !CATALOG_VENDORS.contains(&vendor) {
        return Err(CatalogError(format!(
            "no public catalog for {vendor:?}; pick one of: {}",
            CATALOG_VENDORS.join(", ")
        )));
    }
    let base = cfg.base_url(vendor).map_err(|e| CatalogError(e.to_string()))?;
    Ok(format!("{base}/models"))
}

pub fn cache_path(cfg: &Config, vendor: &str) -> PathBuf {
    PathBuf::from(&cfg.data_dir)
        .join("catalog")
        .join(format!("{vendor}.json"))
}

fn read_cache(path: &Path) -> Option<(f64, Vec<Model>)> {
    let raw = fs::read_to_string(path).ok()?;
    let val: Value = serde_json::from_str(&raw).ok()?;
    let fetched_at = val.get("fetched_at")?.as_f64()?;
    let rows = val.get("models")?.as_array()?;
    let mut models = Vec::with_capacity(rows.len());
    for row in rows {
        let id = row.get("id")?.as_str()?;
        let name = row.get("name")?.as_str()?;
        let vision = row.get("vision")?.as_bool()?;
        let tools = row.get("tools")?.as_bool()?;
        let context = row.get("context")?.as_u64()?;
        if id.trim().is_empty() {
            return None;
        }
        models.push(Model {
            id: id.to_string(),
            name: name.to_string(),
            vision,
            tools,
            context,
            tested: false,
        });
    }
    Some((fetched_at, models))
}

fn write_cache(path: &Path, fetched_at: f64, models: &[Model]) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let rows: Vec<Value> = models
        .iter()
        .map(|m| json!({"id": m.id, "name": m.name, "vision": m.vision, "tools": m.tools, "context": m.context}))
        .collect();
    let payload = serde_json::to_vec(&json!({"fetched_at": fetched_at, "models": rows}))?;
    let tmp = path.with_extension(format!("tmp-{}", std::process::id()));
    fs::write(&tmp, payload)?;
    fs::rename(&tmp, path)
}

pub async fn fetch(url: &str) -> Result<Value, CatalogError> {
    let parsed = Url::parse(url).map_err(|_| CatalogError("invalid catalog URL".into()))?;
    let host = parsed.host_str().unwrap_or("catalog").to_string();
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(15))
        .redirect(Policy::none())
        .no_proxy()
        .user_agent(USER_AGENT)
        .build()
        .map_err(|e| CatalogError(e.to_string()))?;
    let resp = client
        .get(url)
        .header("accept", "application/json")
        .send()
        .await
        .map_err(|e| CatalogError(e.to_string()))?;
    let status = resp.status().as_u16();
    if status >= 400 {
        return Err(CatalogError(format!("HTTP {status} from {host}")));
    }
    let bytes = resp.bytes().await.map_err(|e| CatalogError(e.to_string()))?;
    if bytes.len() > MAX_BYTES {
        return Err(CatalogError(format!(
            "catalog from {host} is larger than {} MB",
            MAX_BYTES / (1 << 20)
        )));
    }
    serde_json::from_slice(&bytes).map_err(|_| CatalogError(format!("catalog from {host} is not JSON")))
}

fn now_epoch() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
}

pub async fn load(
    vendor: &str,
    cfg: &Config,
    refresh: bool,
    tested_path: Option<&Path>,
) -> Result<Catalog, CatalogError> {
    let url = catalog_url(vendor, cfg)?;
    let path = cache_path(cfg, vendor);
    let cached = read_cache(&path);
    let now = now_epoch();
    let mut cat = if let Some((ts, models)) = &cached
        && !refresh
        && now - *ts >= 0.0
        && now - *ts < TTL_S
    {
        Catalog {
            vendor: vendor.to_string(),
            models: models.clone(),
            fetched_at: *ts,
            source: "cache".into(),
        }
    } else {
        match fetch(&url).await.and_then(|body| parse(vendor, &body)) {
            Ok(models) => {
                let source = if write_cache(&path, now, &models).is_ok() {
                    "network"
                } else {
                    "network (cache write failed)"
                };
                Catalog {
                    vendor: vendor.to_string(),
                    models,
                    fetched_at: now,
                    source: source.into(),
                }
            }
            Err(err) => {
                let Some((ts, models)) = cached else {
                    return Err(CatalogError(format!(
                        "could not fetch the {vendor} catalog ({}) and there is no cached copy",
                        err.0
                    )));
                };
                Catalog {
                    vendor: vendor.to_string(),
                    models,
                    fetched_at: ts,
                    source: format!("stale cache (network failed: {})", err.0),
                }
            }
        }
    };
    let tested = tested_ids(vendor, tested_path);
    for m in &mut cat.models {
        m.tested = tested.contains(&m.id);
    }
    Ok(cat)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_openrouter_and_vercel_catalogs() {
        let or_body = json!({
            "data": [
                {
                    "id": "openai/gpt-6-luna",
                    "name": "GPT-6 Luna",
                    "architecture": {"input_modalities": ["text", "image"], "output_modalities": ["text"]},
                    "supported_parameters": ["tools", "temperature"],
                    "context_length": 128000
                },
                {
                    "id": "text/only",
                    "architecture": {"input_modalities": ["text"], "output_modalities": ["text"]},
                    "supported_parameters": []
                }
            ]
        });
        let models = parse("openrouter", &or_body).unwrap();
        assert_eq!(models.len(), 2);
        assert!(models[0].drives_colleo());
        assert!(!models[1].drives_colleo());
        assert_eq!(format_utc(0), "1970-01-01 00:00 UTC");
    }
}

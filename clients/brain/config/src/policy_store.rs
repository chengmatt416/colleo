//! Zero-hardcode RuntimeConfig & HMAC-SHA256 SecurityPolicyStore.
//! Port of `src/colleo/policy_store.py`.

use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use hmac::{Hmac, KeyInit, Mac};
use serde_json::Value;
use sha2::Sha256;

type HmacSha256 = Hmac<Sha256>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PolicyError {
    ConfigValidation(String),
    Tamper(String),
    Permission(String),
}

impl std::fmt::Display for PolicyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PolicyError::ConfigValidation(m) | PolicyError::Tamper(m) | PolicyError::Permission(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for PolicyError {}

pub type PolicyTamperError = PolicyError;

pub trait PolicyKeyring: Send + Sync {
    fn get_key(&self) -> Option<Vec<u8>>;
    fn set_key(&self, key: &[u8]) -> Result<(), PolicyError>;
}

pub struct FileKeyring {
    pub path: PathBuf,
}

impl PolicyKeyring for FileKeyring {
    fn get_key(&self) -> Option<Vec<u8>> {
        let text = fs::read_to_string(&self.path).ok()?;
        hex::decode(text.trim()).ok()
    }

    fn set_key(&self, key: &[u8]) -> Result<(), PolicyError> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        }
        let mut opts = OpenOptions::new();
        opts.write(true).create(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        let mut f = opts
            .open(&self.path)
            .map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        f.write_all(hex::encode(key).as_bytes())
            .map_err(|e| PolicyError::ConfigValidation(e.to_string()))
    }
}

fn canonical_json(v: &Value) -> Vec<u8> {
    let sorted = sort_value(v);
    serde_json::to_vec(&sorted).expect("canonical JSON")
}

fn sort_value(v: &Value) -> Value {
    match v {
        Value::Object(m) => {
            let ordered: BTreeMap<String, Value> = m.iter().map(|(k, val)| (k.clone(), sort_value(val))).collect();
            let mut out = serde_json::Map::new();
            for (k, val) in ordered {
                out.insert(k, val);
            }
            Value::Object(out)
        }
        Value::Array(a) => Value::Array(a.iter().map(sort_value).collect()),
        other => other.clone(),
    }
}

fn matches_type(v: &Value, kind: &str) -> bool {
    match kind {
        "object" => v.is_object(),
        "array" => v.is_array(),
        "string" => v.is_string(),
        "boolean" => v.is_boolean(),
        "integer" => v.is_i64() || v.is_u64(),
        "number" => v.is_number(),
        "null" => v.is_null(),
        _ => false,
    }
}

pub fn validate_against_schema(value: &Value, schema: &Value, path: &str) -> Result<(), PolicyError> {
    if let Some(c) = schema.get("const")
        && value != c
    {
        return Err(PolicyError::ConfigValidation(format!(
            "{path}: expected constant {c}, got {value}"
        )));
    }
    if let Some(t) = schema.get("type") {
        let ok = if let Some(s) = t.as_str() {
            matches_type(value, s)
        } else if let Some(arr) = t.as_array() {
            arr.iter().filter_map(Value::as_str).any(|k| matches_type(value, k))
        } else {
            true
        };
        if !ok {
            return Err(PolicyError::ConfigValidation(format!(
                "{path}: type mismatch for {value}"
            )));
        }
    }
    if let Some(en) = schema.get("enum").and_then(Value::as_array)
        && !en.contains(value)
    {
        return Err(PolicyError::ConfigValidation(format!(
            "{path}: value {value} not in enum"
        )));
    }
    if let Some(s) = value.as_str()
        && let Some(min_len) = schema.get("minLength").and_then(Value::as_u64)
        && (s.chars().count() as u64) < min_len
    {
        return Err(PolicyError::ConfigValidation(format!(
            "{path}: shorter than minLength {min_len}"
        )));
    }
    if let Some(n) = value.as_f64() {
        if let Some(min) = schema.get("minimum").and_then(Value::as_f64)
            && n < min
        {
            return Err(PolicyError::ConfigValidation(format!("{path}: {n} < minimum {min}")));
        }
        if let Some(max) = schema.get("maximum").and_then(Value::as_f64)
            && n > max
        {
            return Err(PolicyError::ConfigValidation(format!("{path}: {n} > maximum {max}")));
        }
    }
    if let (Some(arr), Some(item_schema)) = (value.as_array(), schema.get("items")) {
        for (i, item) in arr.iter().enumerate() {
            validate_against_schema(item, item_schema, &format!("{path}[{i}]"))?;
        }
    }
    if let Some(obj) = value.as_object() {
        if let Some(req) = schema.get("required").and_then(Value::as_array) {
            for r in req.iter().filter_map(Value::as_str) {
                if !obj.contains_key(r) {
                    return Err(PolicyError::ConfigValidation(format!(
                        "{path}: missing required key {r:?}"
                    )));
                }
            }
        }
        let props = schema.get("properties").and_then(Value::as_object);
        if schema.get("additionalProperties").and_then(Value::as_bool) == Some(false)
            && let Some(p) = props
        {
            for k in obj.keys() {
                if !p.contains_key(k) {
                    return Err(PolicyError::ConfigValidation(format!("{path}: unknown key {k:?}")));
                }
            }
        }
        if let Some(p) = props {
            for (k, v) in obj {
                if let Some(ps) = p.get(k) {
                    validate_against_schema(v, ps, &format!("{path}.{k}"))?;
                }
            }
        }
    }
    Ok(())
}

#[derive(Debug, Clone)]
pub struct RuntimeConfig {
    pub raw: Value,
    pub source_path: PathBuf,
}

impl RuntimeConfig {
    pub fn load(config_path: &Path, schema_path: &Path) -> Result<Self, PolicyError> {
        let schema_txt = fs::read_to_string(schema_path).map_err(|_| {
            PolicyError::ConfigValidation(format!("Runtime config schema missing: {}", schema_path.display()))
        })?;
        let data_txt = fs::read_to_string(config_path).map_err(|_| {
            PolicyError::ConfigValidation(format!("Runtime config manifest missing: {}", config_path.display()))
        })?;
        let schema: Value =
            serde_json::from_str(&schema_txt).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        let data: Value = serde_json::from_str(&data_txt).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        validate_against_schema(&data, &schema, "$")?;
        Ok(Self {
            raw: data,
            source_path: config_path.to_path_buf(),
        })
    }

    pub fn section(&self, key: &str) -> &Value {
        &self.raw[key]
    }

    fn contains_str(&self, list_key: &str, needle: &str) -> bool {
        self.raw["app_classifications"][list_key]
            .as_array()
            .is_some_and(|a| a.iter().any(|v| v.as_str() == Some(needle)))
    }

    pub fn is_browser(&self, bundle_id: &str) -> bool {
        self.contains_str("browser_bundle_ids", bundle_id)
    }

    pub fn is_excluded_app(&self, bundle_id: &str) -> bool {
        self.contains_str("excluded_bundle_ids", bundle_id)
    }

    pub fn is_exclusive_per_app(&self, bundle_id: &str) -> bool {
        self.contains_str("exclusive_per_app_bundle_ids", bundle_id)
    }
}

pub struct SecurityPolicyStore {
    pub policy_path: PathBuf,
    pub schema_path: PathBuf,
    pub mac_path: PathBuf,
    keyring: Box<dyn PolicyKeyring>,
}

impl SecurityPolicyStore {
    pub fn new(policy_path: PathBuf, schema_path: PathBuf, mac_path: PathBuf, keyring: Box<dyn PolicyKeyring>) -> Self {
        Self {
            policy_path,
            schema_path,
            mac_path,
            keyring,
        }
    }

    fn compute_mac(canonical: &[u8], key: &[u8]) -> Result<Vec<u8>, PolicyError> {
        let mut mac =
            <HmacSha256 as KeyInit>::new_from_slice(key).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        mac.update(canonical);
        Ok(mac.finalize().into_bytes().to_vec())
    }

    pub fn sign_and_save(&self, policy_data: &Value, boss_confirmed: bool) -> Result<(), PolicyError> {
        if !boss_confirmed {
            return Err(PolicyError::Permission(
                "Security policy modifications require explicit Boss confirmation.".into(),
            ));
        }
        let schema_txt = fs::read_to_string(&self.schema_path)
            .map_err(|_| PolicyError::ConfigValidation("Security policy schema missing".into()))?;
        let schema: Value =
            serde_json::from_str(&schema_txt).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        validate_against_schema(policy_data, &schema, "$")?;

        let key = match self.keyring.get_key() {
            Some(k) => k,
            None => {
                let mut buf = [0u8; 32];
                getrandom::fill(&mut buf).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
                self.keyring.set_key(&buf)?;
                buf.to_vec()
            }
        };
        if let Some(parent) = self.policy_path.parent() {
            fs::create_dir_all(parent).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        }
        let pretty =
            serde_json::to_string_pretty(policy_data).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        fs::write(&self.policy_path, format!("{pretty}\n"))
            .map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        let sig = Self::compute_mac(&canonical_json(policy_data), &key)?;
        fs::write(&self.mac_path, format!("{}\n", hex::encode(sig)))
            .map_err(|e| PolicyError::ConfigValidation(e.to_string()))
    }

    pub fn load_and_verify(&self) -> Result<Value, PolicyError> {
        let schema_txt = fs::read_to_string(&self.schema_path)
            .map_err(|_| PolicyError::ConfigValidation("Security policy schema missing".into()))?;
        let policy_txt = fs::read_to_string(&self.policy_path)
            .map_err(|_| PolicyError::Tamper("Security policy file missing".into()))?;
        let mac_txt = fs::read_to_string(&self.mac_path)
            .map_err(|_| PolicyError::Tamper("Security policy signature missing".into()))?;
        let key = self
            .keyring
            .get_key()
            .ok_or_else(|| PolicyError::Tamper("Security policy integrity key missing".into()))?;
        let schema: Value =
            serde_json::from_str(&schema_txt).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        let data: Value =
            serde_json::from_str(&policy_txt).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        validate_against_schema(&data, &schema, "$")?;

        let actual = hex::decode(mac_txt.trim())
            .map_err(|_| PolicyError::Tamper("Security policy signature malformed".into()))?;
        let mut mac =
            <HmacSha256 as KeyInit>::new_from_slice(&key).map_err(|e| PolicyError::ConfigValidation(e.to_string()))?;
        mac.update(&canonical_json(&data));
        mac.verify_slice(&actual).map_err(|_| {
            PolicyError::Tamper(
                "Security policy integrity check FAILED (HMAC mismatch). Privileged vault and lockdown operations are locked until Boss re-verifies.".into(),
            )
        })?;
        Ok(data)
    }

    pub fn require_verified(&self) -> Result<Value, PolicyError> {
        self.load_and_verify()
    }

    pub fn is_lockdown_authorized(&self, target_app: &str, action_class: &str) -> Result<Option<Value>, PolicyError> {
        let policy = self.require_verified()?;
        Ok(policy["lockdown_policies"].as_array().and_then(|arr| {
            arr.iter()
                .find(|r| {
                    r["target_app"].as_str() == Some(target_app) && r["action_class"].as_str() == Some(action_class)
                })
                .cloned()
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn policy_store_detects_tampering() {
        let dir = std::env::temp_dir().join(format!("colleo-policy-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
        let store = SecurityPolicyStore::new(
            dir.join("policy.json"),
            root.join("config/security_policy.schema.json"),
            dir.join("policy.mac"),
            Box::new(FileKeyring {
                path: dir.join("policy.key"),
            }),
        );
        let default_pol: Value =
            serde_json::from_str(&fs::read_to_string(root.join("config/security_policy.default.json")).unwrap())
                .unwrap();
        assert!(store.sign_and_save(&default_pol, false).is_err());
        store.sign_and_save(&default_pol, true).unwrap();
        assert!(store.load_and_verify().is_ok());

        // Tamper with file: must fail closed.
        let mut bad = default_pol;
        bad["safety_gate_rules"]["risk_threshold"] = serde_json::json!(0.99);
        fs::write(dir.join("policy.json"), serde_json::to_string(&bad).unwrap()).unwrap();
        assert!(matches!(store.load_and_verify(), Err(PolicyError::Tamper(_))));
        let _ = fs::remove_dir_all(&dir);
    }
}

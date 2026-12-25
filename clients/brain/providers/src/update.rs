//! Signed release update checker and verified downloader.
//! Port of `src/colleo/update.py`.

use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::Write;
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::time::Duration;

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use futures_util::StreamExt;
use reqwest::redirect::Policy;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use url::Url;

pub const FEED_REPO: &str = "chengmatt416/colleo";
pub const USER_AGENT: &str = "Colleo-update-check";
pub const MANIFEST_NAME: &str = "colleo-update.json";
pub const SIGNATURE_NAME: &str = "colleo-update.json.sig";
pub const MAX_API_BYTES: usize = 4 * 1024 * 1024;
pub const MAX_MANIFEST_BYTES: usize = 64 * 1024;
pub const MAX_SIGNATURE_BYTES: usize = 4 * 1024;
pub const MAX_ASSET_BYTES: u64 = 2 * 1024 * 1024 * 1024;
pub const MAX_REDIRECTS: usize = 5;
pub const TEST_FEED_ENV: &str = "COLLEO_UPDATE_TEST_FEED";
pub const TEST_KEYS_ENV: &str = "COLLEO_UPDATE_TEST_KEYS";

const GITHUB_HOSTS: &[&str] = &[
    "github.com",
    "api.github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
];
const EMBEDDED_KEYS: &str = include_str!("../../../../src/colleo/update_keys.json");

#[derive(Debug, Clone)]
pub struct UpdateError(pub String);

impl std::fmt::Display for UpdateError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for UpdateError {}

#[derive(Debug, Clone)]
pub struct Feed {
    pub repo: String,
    pub api_base: String,
    pub download_base: String,
    pub allowed: HashSet<String>,
    pub scheme: String,
    pub keys_file: Option<PathBuf>,
}

impl Default for Feed {
    fn default() -> Self {
        Self {
            repo: FEED_REPO.to_string(),
            api_base: "https://api.github.com".into(),
            download_base: "https://github.com".into(),
            allowed: GITHUB_HOSTS.iter().map(|s| (*s).to_string()).collect(),
            scheme: "https".into(),
            keys_file: None,
        }
    }
}

impl Feed {
    pub fn releases_api(&self) -> String {
        format!("{}/repos/{}/releases?per_page=20", self.api_base, self.repo)
    }

    pub fn releases_page(&self) -> String {
        format!("{}/{}/releases", self.download_base, self.repo)
    }

    pub fn asset_url(&self, tag: &str, name: &str) -> String {
        format!("{}/{}/releases/download/{tag}/{name}", self.download_base, self.repo)
    }

    pub fn check_url(&self, raw: &str) -> Result<(), UpdateError> {
        let u = Url::parse(raw).map_err(|_| UpdateError("Refused an invalid update URL.".into()))?;
        let host = u.host_str().unwrap_or("").to_ascii_lowercase();
        let netloc = match u.port() {
            Some(p) => format!("{host}:{p}"),
            None => host,
        };
        if u.scheme() != self.scheme
            || !self.allowed.contains(&netloc)
            || !u.username().is_empty()
            || u.password().is_some()
        {
            return Err(UpdateError(format!(
                "Refused a download from {}://{netloc}: updates come only from GitHub over HTTPS.",
                u.scheme()
            )));
        }
        Ok(())
    }

    pub fn loopback(base: &str, keys_file: Option<PathBuf>) -> Result<Self, UpdateError> {
        let u = Url::parse(base.trim_end_matches('/'))
            .map_err(|_| UpdateError(format!("{TEST_FEED_ENV} must be http://127.0.0.1:PORT")))?;
        let host = u.host_str().unwrap_or("").to_ascii_lowercase();
        let is_loop = host == "localhost"
            || host
                .trim_matches(['[', ']'])
                .parse::<IpAddr>()
                .is_ok_and(|ip| ip.is_loopback());
        let Some(port) = u.port() else {
            return Err(UpdateError(format!("{TEST_FEED_ENV} must be http://127.0.0.1:PORT")));
        };
        if u.scheme() != "http" || !is_loop {
            return Err(UpdateError(format!("{TEST_FEED_ENV} must be http://127.0.0.1:PORT")));
        }
        let netloc = format!("{host}:{port}");
        let root = format!("http://{netloc}");
        Ok(Self {
            repo: FEED_REPO.to_string(),
            api_base: format!("{root}/api"),
            download_base: root,
            allowed: HashSet::from([netloc]),
            scheme: "http".into(),
            keys_file,
        })
    }

    pub fn from_env() -> Result<Self, UpdateError> {
        if let Ok(test) = std::env::var(TEST_FEED_ENV)
            && !test.is_empty()
        {
            let keys = std::env::var(TEST_KEYS_ENV)
                .ok()
                .filter(|s| !s.is_empty())
                .map(PathBuf::from);
            return Self::loopback(&test, keys);
        }
        Ok(Self::default())
    }
}

pub fn parse_version(text: &str) -> Result<(u32, u32, u32), UpdateError> {
    let parts: Vec<&str> = text.trim().split('.').collect();
    if parts.len() != 3 {
        return Err(UpdateError(format!("{text:?} is not a version like 1.2.3.")));
    }
    let mut nums = [0u32; 3];
    for (i, p) in parts.iter().enumerate() {
        if p.is_empty() || p.len() > 6 || !p.bytes().all(|b| b.is_ascii_digit()) {
            return Err(UpdateError(format!("{text:?} is not a version like 1.2.3.")));
        }
        if p.len() > 1 && p.starts_with('0') {
            return Err(UpdateError(format!("{text:?} is not a version like 1.2.3.")));
        }
        nums[i] = p
            .parse()
            .map_err(|_| UpdateError(format!("{text:?} is not a version like 1.2.3.")))?;
    }
    Ok((nums[0], nums[1], nums[2]))
}

pub fn tag_version(tag: &str) -> Option<(u32, u32, u32)> {
    tag.strip_prefix('v').and_then(|rest| parse_version(rest).ok())
}

pub fn platform_id() -> &'static str {
    if cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        "macos-arm64"
    } else if cfg!(all(target_os = "windows", target_arch = "x86_64")) {
        "windows-x64"
    } else if cfg!(all(target_os = "linux", target_arch = "x86_64")) {
        "linux-x86_64"
    } else {
        "unknown"
    }
}

pub fn load_keys(path: Option<&Path>) -> Result<Vec<[u8; 32]>, UpdateError> {
    let text = match path {
        Some(p) => match fs::read_to_string(p) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(_) => {
                return Err(UpdateError(
                    "This build's update key file is damaged, so no update can be verified.".into(),
                ));
            }
        },
        None => EMBEDDED_KEYS.to_string(),
    };
    let val: Value = serde_json::from_str(&text)
        .map_err(|_| UpdateError("This build's update key file is damaged, so no update can be verified.".into()))?;
    let entries = val
        .get("keys")
        .and_then(Value::as_array)
        .ok_or_else(|| UpdateError("This build's update key file is damaged, so no update can be verified.".into()))?;
    let mut keys = Vec::new();
    for e in entries {
        let raw_b64 = e.get("ed25519").and_then(Value::as_str).unwrap_or("");
        let decoded = STANDARD.decode(raw_b64).unwrap_or_default();
        if decoded.len() != 32 {
            return Err(UpdateError(
                "This build's update key file has a key that is not an Ed25519 public key.".into(),
            ));
        }
        let mut arr = [0u8; 32];
        arr.copy_from_slice(&decoded);
        keys.push(arr);
    }
    Ok(keys)
}

pub fn verify_signature(manifest: &[u8], signature_b64: &[u8], keys: &[[u8; 32]]) -> Result<(), UpdateError> {
    if keys.is_empty() {
        return Err(UpdateError(
            "This build has no update key, so no update can be verified.".into(),
        ));
    }
    let clean: Vec<u8> = signature_b64
        .iter()
        .copied()
        .filter(|b| !b.is_ascii_whitespace())
        .collect();
    let sig_bytes = STANDARD
        .decode(&clean)
        .map_err(|_| UpdateError("The update's signature is not readable, so the update was refused.".into()))?;
    if sig_bytes.len() != 64 {
        return Err(UpdateError(
            "The update's signature is not readable, so the update was refused.".into(),
        ));
    }
    let sig = Signature::from_slice(&sig_bytes)
        .map_err(|_| UpdateError("The update's signature is not readable, so the update was refused.".into()))?;
    for k in keys {
        if let Ok(vk) = VerifyingKey::from_bytes(k)
            && vk.verify(manifest, &sig).is_ok()
        {
            return Ok(());
        }
    }
    Err(UpdateError(
        "The update is not signed by Colleo's update key, so it was refused.".into(),
    ))
}

#[derive(Debug, Clone)]
pub struct Asset {
    pub platform: String,
    pub name: String,
    pub sha256: String,
    pub size: u64,
    pub team_id: Option<String>,
    pub publisher: Option<String>,
}

#[derive(Debug, Clone)]
pub struct Manifest {
    pub version: String,
    pub tag: String,
    pub published: String,
    pub notes_url: String,
    pub assets: BTreeMap<String, Asset>,
}

fn valid_asset_name(name: &str) -> bool {
    let bytes = name.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 128
        && bytes[0].is_ascii_alphanumeric()
        && !name.contains("..")
        && bytes.iter().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(b))
}

pub fn parse_manifest(raw: &[u8]) -> Result<Manifest, UpdateError> {
    let bad = "The update's manifest is not valid, so the update was refused";
    let val: Value = serde_json::from_slice(raw).map_err(|_| UpdateError(format!("{bad} (not JSON).")))?;
    let obj = val
        .as_object()
        .ok_or_else(|| UpdateError(format!("{bad} (unexpected fields).")))?;
    let expected: HashSet<&str> = ["schema", "version", "tag", "published", "notes_url", "assets"].into();
    if obj.len() != expected.len() || !obj.keys().all(|k| expected.contains(k.as_str())) {
        return Err(UpdateError(format!("{bad} (unexpected fields).")));
    }
    if obj.get("schema").and_then(Value::as_u64) != Some(1) {
        return Err(UpdateError(format!("{bad} (schema must be 1).")));
    }
    let version = obj
        .get("version")
        .and_then(Value::as_str)
        .ok_or_else(|| UpdateError(format!("{bad} (version).")))?;
    parse_version(version)?;
    let tag = obj
        .get("tag")
        .and_then(Value::as_str)
        .ok_or_else(|| UpdateError(format!("{bad} (tag).")))?;
    if tag != format!("v{version}") {
        return Err(UpdateError(format!("{bad} (version {version:?}, tag {tag:?}).")));
    }
    let published = obj
        .get("published")
        .and_then(Value::as_str)
        .ok_or_else(|| UpdateError(format!("{bad} (published).")))?;
    let notes_url = obj
        .get("notes_url")
        .and_then(Value::as_str)
        .ok_or_else(|| UpdateError(format!("{bad} (notes_url).")))?;
    let raw_assets = obj
        .get("assets")
        .and_then(Value::as_object)
        .ok_or_else(|| UpdateError(format!("{bad} (assets).")))?;
    let mut assets = BTreeMap::new();
    for (plat, a_val) in raw_assets {
        let a_obj = a_val
            .as_object()
            .ok_or_else(|| UpdateError(format!("{bad} (asset {plat:?}).")))?;
        let need: HashSet<&str> = match plat.as_str() {
            "macos-arm64" => ["name", "sha256", "size", "team_id"].into(),
            "windows-x64" => ["name", "sha256", "size", "publisher"].into(),
            "linux-x86_64" => ["name", "sha256", "size"].into(),
            _ => return Err(UpdateError(format!("{bad} (asset {plat:?})."))),
        };
        if a_obj.len() != need.len() || !a_obj.keys().all(|k| need.contains(k.as_str())) {
            return Err(UpdateError(format!("{bad} (asset {plat:?}).")));
        }
        let name = a_obj.get("name").and_then(Value::as_str).unwrap_or("");
        let sha256 = a_obj.get("sha256").and_then(Value::as_str).unwrap_or("");
        let size = a_obj.get("size").and_then(Value::as_u64).unwrap_or(0);
        if !valid_asset_name(name) {
            return Err(UpdateError(format!("{bad} (asset name {name:?}).")));
        }
        if sha256.len() != 64 || !sha256.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)) {
            return Err(UpdateError(format!("{bad} (sha256 of {name}).")));
        }
        if size == 0 || size > MAX_ASSET_BYTES {
            return Err(UpdateError(format!("{bad} (size of {name}).")));
        }
        let team_id = a_obj.get("team_id").and_then(Value::as_str).map(String::from);
        if let Some(ref tid) = team_id
            && (tid.len() != 10 || !tid.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()))
        {
            return Err(UpdateError(format!("{bad} (team_id of {name}).")));
        }
        let publisher = a_obj.get("publisher").and_then(Value::as_str).map(String::from);
        assets.insert(
            plat.clone(),
            Asset {
                platform: plat.clone(),
                name: name.to_string(),
                sha256: sha256.to_string(),
                size,
                team_id,
                publisher,
            },
        );
    }
    Ok(Manifest {
        version: version.to_string(),
        tag: tag.to_string(),
        published: published.to_string(),
        notes_url: notes_url.to_string(),
        assets,
    })
}

async fn open_allowed(
    feed: &Feed,
    initial_url: &str,
    accept: &str,
    timeout: Duration,
) -> Result<reqwest::Response, UpdateError> {
    let client = reqwest::Client::builder()
        .timeout(timeout)
        .redirect(Policy::none())
        .no_proxy()
        .build()
        .map_err(|e| UpdateError(e.to_string()))?;
    let mut url = initial_url.to_string();
    for _ in 0..=MAX_REDIRECTS {
        feed.check_url(&url)?;
        let resp = client
            .get(&url)
            .header("Accept", accept)
            .header("User-Agent", USER_AGENT)
            .send()
            .await
            .map_err(|_| UpdateError("Could not reach GitHub. Check your connection and try again.".into()))?;
        let st = resp.status().as_u16();
        if matches!(st, 301 | 302 | 303 | 307 | 308) {
            let loc = resp
                .headers()
                .get("location")
                .and_then(|v| v.to_str().ok())
                .ok_or_else(|| UpdateError("GitHub sent a redirect without a destination.".into()))?;
            let base = Url::parse(&url).map_err(|_| UpdateError("Invalid redirect base".into()))?;
            url = base
                .join(loc)
                .map_err(|_| UpdateError("Invalid redirect destination".into()))?
                .to_string();
            continue;
        }
        if st != 200 {
            return Err(match st {
                404 => UpdateError("The release or one of its files was not found on GitHub.".into()),
                403 | 429 => UpdateError("GitHub is limiting requests right now. Try again in an hour.".into()),
                _ => UpdateError(format!("GitHub answered {st}. Try again later.")),
            });
        }
        return Ok(resp);
    }
    Err(UpdateError("Too many redirects from GitHub.".into()))
}

async fn fetch_capped(
    feed: &Feed,
    url: &str,
    cap: usize,
    accept: &str,
    timeout: Duration,
) -> Result<Vec<u8>, UpdateError> {
    let resp = open_allowed(feed, url, accept, timeout).await?;
    let mut out = Vec::new();
    let mut stream = resp.bytes_stream();
    while let Some(chunk_res) = stream.next().await {
        let chunk = chunk_res
            .map_err(|_| UpdateError("Could not reach GitHub. Check your connection and try again.".into()))?;
        if out.len().saturating_add(chunk.len()) > cap {
            return Err(UpdateError(
                "A file from GitHub was larger than allowed, so it was refused.".into(),
            ));
        }
        out.extend_from_slice(&chunk);
    }
    Ok(out)
}

pub fn pick_release(releases: &[Value], current: (u32, u32, u32)) -> Option<&Value> {
    let mut best: Option<&Value> = None;
    let mut best_v = current;
    for r in releases {
        if r.get("draft").and_then(Value::as_bool) != Some(false)
            || r.get("prerelease").and_then(Value::as_bool) != Some(false)
        {
            continue;
        }
        let tag = r.get("tag_name").and_then(Value::as_str).unwrap_or("");
        let Some(v) = tag_version(tag) else { continue };
        if v <= best_v {
            continue;
        }
        let names: HashSet<&str> = r
            .get("assets")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|a| a.get("name").and_then(Value::as_str))
            .collect();
        if names.contains(MANIFEST_NAME) && names.contains(SIGNATURE_NAME) {
            best = Some(r);
            best_v = v;
        }
    }
    best
}

pub async fn check(
    current_version: &str,
    platform: Option<&str>,
    feed: &Feed,
    timeout: Duration,
) -> Result<Value, UpdateError> {
    let current = parse_version(current_version)?;
    let plat = platform.unwrap_or(platform_id());
    let keys = load_keys(feed.keys_file.as_deref())?;
    if keys.is_empty() {
        return Ok(json!({
            "status": "no_key",
            "current": current_version,
            "platform": plat,
            "releases_url": feed.releases_page(),
            "message": "This build has no update key, so it cannot verify updates. Download new versions from the releases page."
        }));
    }
    let raw = fetch_capped(
        feed,
        &feed.releases_api(),
        MAX_API_BYTES,
        "application/vnd.github+json",
        timeout,
    )
    .await?;
    let val: Value = serde_json::from_slice(&raw)
        .map_err(|_| UpdateError("GitHub's answer was not readable. Try again later.".into()))?;
    let Some(rel) = val.as_array().and_then(|arr| pick_release(arr, current)) else {
        return Ok(json!({
            "status": "up_to_date",
            "current": current_version,
            "platform": plat,
            "releases_url": feed.releases_page(),
            "message": "Colleo is up to date."
        }));
    };
    let tag = rel["tag_name"].as_str().unwrap_or("");
    let manifest_raw = fetch_capped(
        feed,
        &feed.asset_url(tag, MANIFEST_NAME),
        MAX_MANIFEST_BYTES,
        "application/octet-stream",
        timeout,
    )
    .await?;
    let sig_raw = fetch_capped(
        feed,
        &feed.asset_url(tag, SIGNATURE_NAME),
        MAX_SIGNATURE_BYTES,
        "application/octet-stream",
        timeout,
    )
    .await?;
    verify_signature(&manifest_raw, &sig_raw, &keys)?;
    let m = parse_manifest(&manifest_raw)?;
    if m.tag != tag {
        return Err(UpdateError(format!(
            "The signed manifest is for {}, not {tag}, so the update was refused.",
            m.tag
        )));
    }
    if parse_version(&m.version)? <= current {
        return Err(UpdateError(
            "The update would go back to an older version, so it was refused.".into(),
        ));
    }
    let Some(a) = m.assets.get(plat) else {
        return Ok(json!({
            "status": "no_build",
            "current": current_version,
            "version": m.version,
            "platform": plat,
            "releases_url": feed.releases_page(),
            "message": format!("Colleo {} has no build for this computer ({plat}).", m.version)
        }));
    };
    Ok(json!({
        "status": "available",
        "current": current_version,
        "version": m.version,
        "tag": m.tag,
        "published": m.published,
        "notes_url": format!("{}/{}/releases/tag/{tag}", feed.download_base, feed.repo),
        "releases_url": feed.releases_page(),
        "platform": a.platform,
        "asset": {
            "name": a.name,
            "size": a.size,
            "sha256": a.sha256,
            "team_id": a.team_id,
            "publisher": a.publisher,
        }
    }))
}

pub async fn download(
    current_version: &str,
    to_dir: &Path,
    platform: Option<&str>,
    feed: &Feed,
    timeout: Duration,
) -> Result<Value, UpdateError> {
    let checked = check(current_version, platform, feed, timeout).await?;
    if checked["status"].as_str() != Some("available") {
        return Err(UpdateError(
            checked["message"].as_str().unwrap_or("No update available.").into(),
        ));
    }
    let tag = checked["tag"].as_str().unwrap_or("");
    let name = checked["asset"]["name"].as_str().unwrap_or("");
    let expected_size = checked["asset"]["size"].as_u64().unwrap_or(0);
    let expected_sha = checked["asset"]["sha256"].as_str().unwrap_or("");
    fs::create_dir_all(to_dir).map_err(|e| UpdateError(e.to_string()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(to_dir, fs::Permissions::from_mode(0o700));
    }
    let final_path = to_dir.join(name);
    let part_path = to_dir.join(format!(".download-{}.part", std::process::id()));
    let resp = open_allowed(feed, &feed.asset_url(tag, name), "application/octet-stream", timeout).await?;
    let mut fh = File::create(&part_path).map_err(|e| UpdateError(e.to_string()))?;
    let mut hasher = Sha256::new();
    let mut got = 0u64;
    let mut stream = resp.bytes_stream();
    while let Some(chunk_res) = stream.next().await {
        let chunk = match chunk_res {
            Ok(c) => c,
            Err(_) => {
                drop(fh);
                let _ = fs::remove_file(&part_path);
                return Err(UpdateError(
                    "Could not reach GitHub. Check your connection and try again.".into(),
                ));
            }
        };
        got = got.saturating_add(chunk.len() as u64);
        if got > expected_size {
            drop(fh);
            let _ = fs::remove_file(&part_path);
            return Err(UpdateError(
                "The download was larger than the signed manifest says, so it was refused and deleted.".into(),
            ));
        }
        hasher.update(&chunk);
        if fh.write_all(&chunk).is_err() {
            drop(fh);
            let _ = fs::remove_file(&part_path);
            return Err(UpdateError("Could not write the downloaded update.".into()));
        }
    }
    drop(fh);
    if got != expected_size {
        let _ = fs::remove_file(&part_path);
        return Err(UpdateError("The download stopped early. Try again.".into()));
    }
    let digest = hex::encode(hasher.finalize());
    if digest != expected_sha {
        let _ = fs::remove_file(&part_path);
        return Err(UpdateError(
            "The download does not match the signed manifest (SHA-256), so it was refused and deleted.".into(),
        ));
    }
    fs::rename(&part_path, &final_path).map_err(|e| UpdateError(e.to_string()))?;
    let mut out = checked;
    out["status"] = json!("downloaded");
    out["path"] = json!(final_path.to_string_lossy());
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn enforces_github_hosts_semver_and_embedded_keys() {
        let feed = Feed::default();
        assert!(
            feed.check_url("https://api.github.com/repos/chengmatt416/colleo/releases")
                .is_ok()
        );
        assert!(feed.check_url("http://github.com/x").is_err());
        assert!(feed.check_url("https://evil.example/x").is_err());
        assert!(Feed::loopback("https://127.0.0.1:9999", None).is_err());
        assert!(Feed::loopback("http://127.0.0.1:9999", None).is_ok());
        assert_eq!(parse_version("0.9.1").unwrap(), (0, 9, 1));
        assert!(parse_version("01.2.3").is_err());
        assert_eq!(load_keys(None).unwrap().len(), 1);
    }
}

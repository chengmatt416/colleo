//! Embedded Cloudflare Worker assets and `pages.json` manifest from `src/colleo/phone/`.

pub const PAGES_JSON: &str = include_str!("../../../../src/colleo/phone/pages.json");
pub const WORKER_INDEX_JS: &str = include_str!("../../../../src/colleo/phone/worker/index.js");
pub const WORKER_ROOM_JS: &str = include_str!("../../../../src/colleo/phone/worker/room.js");
pub const WORKER_ACCESS_JS: &str = include_str!("../../../../src/colleo/phone/worker/access.js");
pub const WORKER_PUSH_JS: &str = include_str!("../../../../src/colleo/phone/worker/push.js");
pub const WORKER_APP_HTML: &str = include_str!("../../../../src/colleo/phone/worker/app.html");
pub const WORKER_APP_CSS: &str = include_str!("../../../../src/colleo/phone/worker/app.css");
pub const WORKER_APP_JS: &str = include_str!("../../../../src/colleo/phone/worker/app.js.txt");
pub const WORKER_SW_JS: &str = include_str!("../../../../src/colleo/phone/worker/sw.js.txt");
pub const WORKER_WRANGLER: &str = include_str!("../../../../src/colleo/phone/worker/wrangler.jsonc");
pub const WORKER_ICON_PNG: &[u8] = include_bytes!("../../../../src/colleo/phone/worker/icon.png");

/// Scrub secrets and home directory paths before text ever leaves this computer toward a phone.
pub fn tidy(text: &str) -> String {
    let scrubbed = colleo_gate::redact::redact(text, &[]);
    if let Ok(home) = std::env::var("HOME")
        && !home.is_empty()
    {
        return scrubbed.replace(&home, "~");
    }
    scrubbed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_worker_assets_are_non_empty_and_tidy_scrubs_home() {
        assert!(!WORKER_INDEX_JS.is_empty());
        assert!(!WORKER_ICON_PNG.is_empty());
        assert!(serde_json::from_str::<serde_json::Value>(PAGES_JSON).is_ok());
        if let Ok(home) = std::env::var("HOME") {
            let out = tidy(&format!("{home}/secret/file.txt"));
            assert!(out.starts_with("~/"));
        }
    }
}

//! Browser safety rules: URL validation, own-computer check, risky click/form/key confirmation,
//! and strict refusal to fill password, file, or payment card fields.
//! Port of `src/colleo/browser/rules.py`.

use std::collections::HashSet;
use std::net::IpAddr;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::Value;
use url::Url;

fn re_harmless() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(
            r"(?i)^\W*(search|find|look ?up|go|filter|apply filters?|show( results| more)?|next|continue|back|previous|calculate|compare|translate|convert|check availability|搜尋|搜索|搜寻|查詢|查询|查找|篩選|筛选|下一步|下一頁|下一页|繼續|继续|検索|次へ|続ける|검색|다음|계속|buscar|siguiente|continuar|suchen?|weiter|rechercher|chercher|suivant|continuer|cerca|avanti|continua|pesquisar|próximo|zoeken|volgende|szukaj|dalej|поиск|найти|далее|продолжить|بحث|التالي|खोजें|आगे)\W*$",
        )
        .expect("regex")
    })
}

fn re_card() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(r"(?i)\bcc-(number|csc|exp)|card number|\bcvv\b|\bcvc\b|\biban\b|卡號|卡号").expect("regex")
    })
}

fn re_risky() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(
            r"(?i)\b(delete|remove|trash|erase|send|submit|post|publish|reply|forward|buy|purchase|order|checkout|pay|confirm payment|transfer|wire|subscribe|unsubscribe|sign out|log out|deactivate|terminate|reset|wipe|grant|authorize|allow access|revoke)\b|刪除|删除|傳送|传送|送出|發布|发布|購買|购买|付款|結帳|结账|轉帳|转账",
        )
        .expect("regex")
    })
}

fn re_backs_out() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(r"(?i)^\W*(cancel|back|no|close|dismiss|never mind|取消|關閉|关闭|返回)\W*$").expect("regex")
    })
}

pub fn own_computer(url: &str) -> bool {
    let Ok(u) = Url::parse(url) else {
        return false;
    };
    let host = u.host_str().unwrap_or("").to_ascii_lowercase();
    if host == "localhost" || host.ends_with(".localhost") {
        return true;
    }
    host.trim_matches(['[', ']'])
        .parse::<IpAddr>()
        .is_ok_and(|ip| ip.is_loopback() || ip.is_unspecified())
}

pub fn validate_address(raw: &str, closed_ports: &HashSet<u16>) -> Result<String, String> {
    let mut text = raw.trim().to_string();
    let low = text.to_ascii_lowercase();
    if (low.starts_with("localhost") || low.starts_with("127.0.0.1")) && !low.contains("://") {
        text = format!("http://{text}");
    }
    let url = colleo_lines::links::instant_link(&text).unwrap_or(text);
    let parsed = Url::parse(&url).map_err(|_| format!("{:?} is not a web address (http or https)", raw))?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err(format!("{:?} is not a web address (http or https)", raw));
    }
    if let Some(err) = colleo_lines::links::link_error(&url) {
        return Err(err.to_string());
    }
    let port = parsed.port_or_known_default().unwrap_or(80);
    if own_computer(&url) && closed_ports.contains(&port) {
        return Err("that address belongs to Colleo itself".into());
    }
    Ok(url)
}

fn shown_name(facts: &Value) -> String {
    for k in ["name", "label", "title", "placeholder"] {
        if let Some(v) = facts.get(k).and_then(Value::as_str) {
            let trimmed = v.trim();
            if !trimmed.is_empty() {
                return trimmed.chars().take(80).collect();
            }
        }
    }
    String::new()
}

pub fn asks_form(form: Option<&Value>, name: &str) -> String {
    let Some(f) = form else {
        return String::new();
    };
    if re_harmless().is_match(name) {
        return String::new();
    }
    let password = f.get("password").and_then(Value::as_bool) == Some(true);
    let search = f.get("search").and_then(Value::as_bool) == Some(true);
    if search && !password {
        return String::new();
    }
    let method = f.get("method").and_then(Value::as_str).unwrap_or("get");
    let fields = f.get("fields").and_then(Value::as_u64).unwrap_or(0);
    if method != "post" && fields <= 1 && !password && !re_risky().is_match(name) {
        return String::new();
    }
    if name.is_empty() {
        "it sends the form".into()
    } else {
        format!("it sends the form with {name:?}")
    }
}

pub fn asks_click(facts: &Value, url: &str) -> String {
    if own_computer(url) {
        return String::new();
    }
    let name = shown_name(facts);
    let tag = facts.get("tag").and_then(Value::as_str).unwrap_or("");
    if let Some(dialog) = facts.get("dialog").and_then(Value::as_str)
        && re_risky().is_match(dialog)
        && matches!(tag, "button" | "a" | "div" | "span")
        && !re_backs_out().is_match(&name)
    {
        return format!("it answers {:?}", dialog.chars().take(120).collect::<String>());
    }
    if name.is_empty() {
        let inside = format!(
            "{} {}",
            facts.get("id").and_then(Value::as_str).unwrap_or(""),
            facts.get("class").and_then(Value::as_str).unwrap_or("")
        )
        .replace(['-', '_'], " ");
        if re_risky().is_match(&inside) {
            return format!(
                "a button without a name ({})",
                inside.trim().chars().take(60).collect::<String>()
            );
        }
    }
    let headline = tag == "a" && facts.get("href").is_some_and(|v| !v.is_null()) && name.split_whitespace().count() > 5;
    if !name.is_empty() && !headline && re_risky().is_match(&name) {
        return format!("{name:?}");
    }
    let form = facts.get("form");
    if form.and_then(|f| f.get("submits")).and_then(Value::as_bool) == Some(true) {
        asks_form(form, &name)
    } else {
        String::new()
    }
}

pub fn refuse_fill(facts: &Value) -> Result<(), String> {
    match facts.get("type").and_then(Value::as_str) {
        Some("password") => {
            return Err(
                "passwords are typed only by the user: ask them to sign in with Settings > Browser > Sign in".into(),
            );
        }
        Some("file") => return Err("choosing a file is left to the user".into()),
        _ => {}
    }
    let combined = ["autocomplete", "label", "placeholder", "title", "id"]
        .iter()
        .filter_map(|k| facts.get(*k).and_then(Value::as_str))
        .collect::<Vec<_>>()
        .join(" ");
    if re_card().is_match(&combined) {
        return Err("card and bank numbers are typed only by the user".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn validates_urls_asks_risky_clicks_and_refuses_secrets() {
        let closed = HashSet::from([8765u16]);
        assert!(validate_address("http://127.0.0.1:8765/api", &closed).is_err());
        assert_eq!(validate_address("example.com", &closed).unwrap(), "https://example.com");
        assert!(refuse_fill(&json!({"type": "password"})).is_err());
        assert!(refuse_fill(&json!({"autocomplete": "cc-number"})).is_err());
        assert!(refuse_fill(&json!({"type": "text", "placeholder": "Search"})).is_ok());
        assert!(
            !asks_click(
                &json!({"tag": "button", "name": "Delete account"}),
                "https://example.com"
            )
            .is_empty()
        );
        assert!(asks_click(&json!({"tag": "button", "name": "Search"}), "https://example.com").is_empty());
    }
}

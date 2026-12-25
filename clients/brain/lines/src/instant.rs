//! Instant commands: a small English/Spanish grammar matched before any model call.
//! Port of `src/colleo/instant.py`.

use std::sync::OnceLock;

use colleo_pycompat::pattern::Flags;
use colleo_pycompat::re::PyRe;
use colleo_pycompat::text::{is_printable, len, lower, round, strip};
use serde_json::Value;

use crate::commands::{MAX_OPEN_CHARS as MAX_LINK_CHARS, MAX_TYPE_CHARS, quote};
use crate::keys::parse_combo;
use crate::links::{instant_link, link_error};

pub const REPEAT_WINDOW_S: f64 = 15.0;
pub const NOTCH_PX: i64 = 120;
pub const DEFAULT_NOTCHES: i64 = 3;
pub const MAX_NOTCHES: i64 = 30;
pub const MAX_OPEN_CHARS: usize = 60;
pub const PAGE_FRACTION: f64 = 0.85;
pub const MAX_PAGES: i64 = 10;

pub const BROWSER_ONLY: &[&str] = &["find", "back", "forward", "reload", "new_tab"];
const BROWSER_NAMES: &[&str] = &[
    "chrome",
    "msedge",
    "edge",
    "arc",
    "orion",
    "zen",
    "zen browser",
    "duckduckgo",
    "librewolf",
    "tor browser",
    "mullvad browser",
    "waterfox",
    "floorp",
    "vivaldi",
    "sigmaos",
    "dia",
    "comet",
    "thorium",
    "yandex",
    "whale",
    "naver whale",
    "epiphany",
    "gnome web",
    "konqueror",
];

#[derive(Debug, Clone, PartialEq)]
pub struct InstantError(pub String);

impl std::fmt::Display for InstantError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for InstantError {}

#[derive(Debug, Clone, PartialEq)]
pub struct Intent {
    pub kind: String, // open | scroll | press | click | type | repeat
    pub text: String,
    pub keys: Vec<String>,
    pub dx: i64,
    pub dy: i64,
    pub button: String,
    pub count: i64,
    pub scale: f64,
    pub pages: f64,
}

impl Intent {
    fn new(kind: &str) -> Self {
        Self {
            kind: kind.into(),
            text: String::new(),
            keys: Vec::new(),
            dx: 0,
            dy: 0,
            button: "left".into(),
            count: 1,
            scale: 1.0,
            pages: 0.0,
        }
    }
}

fn rx(pat: &'static str, ci: bool) -> PyRe {
    PyRe::new(
        pat,
        Flags {
            ignore_case: ci,
            ..Flags::default()
        },
    )
}

fn sub_first(re: &PyRe, text: &str, repl: &str) -> String {
    re.sub(text, 1, |_| repl.to_string())
}

fn is_macos(platform: Option<&str>) -> bool {
    match platform {
        Some(p) => lower(strip(p)) == "macos",
        None => cfg!(target_os = "macos"),
    }
}

pub fn is_browser(app: Option<&str>) -> bool {
    let Some(app) = app else { return false };
    let mut name = lower(strip(app));
    if let Some(stripped) = name.strip_suffix(".exe") {
        name = stripped.trim().to_string();
    }
    if BROWSER_NAMES.contains(&name.as_str()) {
        return true;
    }
    static FAM: OnceLock<PyRe> = OnceLock::new();
    let re = FAM.get_or_init(|| {
        rx(
            r"^(?:google\s+chrome|chromium|microsoft\s+edge|mozilla\s+firefox|firefox|safari|brave(?:\s+browser)?|opera)(?:\s.*)?$",
            false,
        )
    });
    re.is_search(&name)
}

fn shortcut_keys(name: &str, platform: Option<&str>) -> Vec<String> {
    let mac = is_macos(platform);
    match name {
        "back" => {
            if mac {
                vec!["cmd".into(), "[".into()]
            } else {
                vec!["alt".into(), "left".into()]
            }
        }
        "forward" => {
            if mac {
                vec!["cmd".into(), "]".into()]
            } else {
                vec!["alt".into(), "right".into()]
            }
        }
        _ => {
            let key = match name {
                "find" => "f",
                "reload" => "r",
                "new_tab" => "t",
                "undo" => "z",
                _ => "z",
            };
            vec![(if mac { "cmd" } else { "control" }).into(), key.into()]
        }
    }
}

fn quoted(s: &str) -> Option<&str> {
    let s = strip(s);
    let mut chars = s.chars();
    let first = chars.next()?;
    let last = chars.last()?;
    if (first == last && matches!(first, '"' | '\'' | '“')) || (first == '“' && last == '”') {
        let start = first.len_utf8();
        let end = s.len() - last.len_utf8();
        Some(&s[start..end])
    } else {
        None
    }
}

fn small_num(word: &str) -> Option<i64> {
    match word {
        "a" | "one" | "1" => Some(1),
        "two" => Some(2),
        "three" => Some(3),
        "four" => Some(4),
        "five" => Some(5),
        _ => None,
    }
}

fn strip_accents_nfc_lite(s: &str) -> String {
    // Handle common decomposed Spanish accents (e.g. a\u{0301} -> á, n\u{0303} -> ñ, u\u{0301} -> ú).
    let mut out = String::with_capacity(s.len());
    let chars: Vec<char> = s.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if i + 1 < chars.len() {
            let next = chars[i + 1];
            let composed = match (c, next) {
                ('a', '\u{0301}') => Some('á'),
                ('e', '\u{0301}') => Some('é'),
                ('i', '\u{0301}') => Some('í'),
                ('o', '\u{0301}') => Some('ó'),
                ('u', '\u{0301}') => Some('ú'),
                ('n', '\u{0303}') => Some('ñ'),
                _ => None,
            };
            if let Some(ch) = composed {
                out.push(ch);
                i += 2;
                continue;
            }
        }
        out.push(c);
        i += 1;
    }
    out
}

/// Match an utterance against the instant command grammar.
pub fn match_instant(
    text: &str,
    last_scroll: Option<(f64, i64, i64)>,
    now: Option<f64>,
    platform: Option<&str>,
    app: Option<&str>,
) -> Option<Intent> {
    static POLITE: OnceLock<PyRe> = OnceLock::new();
    static PLEASE_SUFFIX: OnceLock<PyRe> = OnceLock::new();
    static TASKY: OnceLock<PyRe> = OnceLock::new();
    static ARTICLE: OnceLock<PyRe> = OnceLock::new();
    static OPEN_NAME: OnceLock<PyRe> = OnceLock::new();
    static SCROLL: OnceLock<PyRe> = OnceLock::new();
    static PAGE_SCROLL: OnceLock<PyRe> = OnceLock::new();
    static PAGE_KEY: OnceLock<PyRe> = OnceLock::new();
    static ANOTHER_PAGE: OnceLock<PyRe> = OnceLock::new();
    static TAB: OnceLock<PyRe> = OnceLock::new();
    static ZOOM: OnceLock<PyRe> = OnceLock::new();
    static CLICK: OnceLock<PyRe> = OnceLock::new();
    static REPEAT: OnceLock<PyRe> = OnceLock::new();
    static SHORTCUTS: OnceLock<Vec<(&'static str, PyRe)>> = OnceLock::new();

    if strip(text).contains('\n') || len(text) > MAX_TYPE_CHARS + 16 {
        return None;
    }
    let polite = POLITE.get_or_init(|| {
        rx(
            r"^(?:please\s+|hey\s+colleo[,\s]+|colleo[,\s]+|can you\s+|could you\s+)+",
            true,
        )
    });
    let please_suffix = PLEASE_SUFFIX.get_or_init(|| rx(r"\splease[.!]*$", true));

    let mut request = sub_first(polite, strip(text), "");
    if let Some(m) = please_suffix.search(&request).and_then(|c| c.get(0)) {
        let prefix = request[..m.start()].trim_end();
        request = prefix.strip_suffix(',').unwrap_or(prefix).to_string();
    }

    if let Some((v, r)) = request.split_once(char::is_whitespace)
        && lower(v) == "open"
    {
        let rest = r.trim_start();
        if !rest.is_empty() {
            let q = quoted(rest);
            if q.is_some() || !rest.chars().any(char::is_whitespace) {
                let candidate = q.unwrap_or(rest);
                let mut link = instant_link(candidate);
                if q.is_none()
                    && rest.ends_with('.')
                    && !rest.contains('/')
                    && !rest.contains('#')
                    && !rest.contains('?')
                    && !link.as_deref().is_some_and(|l| l.starts_with("https://"))
                    && let Some(retry) = instant_link(&rest[..rest.len() - 1])
                    && retry.starts_with("https://")
                {
                    link = Some(retry);
                }
                if let Some(l) = link {
                    let mut it = Intent::new("open");
                    it.text = l;
                    return Some(it);
                }
            }
        }
    }

    let s = request
        .replace('’', "'")
        .trim_end_matches([' ', '.', '!'])
        .trim()
        .to_string();
    if s.is_empty() {
        return None;
    }
    let low = lower(&s);
    let (verb, rest) = match s.find(char::is_whitespace) {
        Some(idx) => (lower(&s[..idx]), s[idx..].trim().to_string()),
        None => (lower(&s), String::new()),
    };

    if !s.chars().any(|c| matches!(c, '"' | '\'' | '“' | '”' | '‘' | '«' | '»')) {
        let norm = strip_accents_nfc_lite(&low)
            .trim_start_matches(['¡', '¿'])
            .trim()
            .to_string();
        let shortcuts = SHORTCUTS.get_or_init(|| {
            vec![
                (
                    "find",
                    rx(
                        r"^(?:find|find\s+(?:on|in)\s+(?:this\s+|the\s+)?page|(?:open|show)\s+(?:the\s+)?find(?:\s+bar)?|search\s+(?:on\s+)?(?:this|the)\s+page|abr[ea]\s+(?:la\s+)?barra\s+de\s+b[uú]squeda|buscar\s+en\s+(?:la|esta)\s+p[aá]gina)$",
                        true,
                    ),
                ),
                (
                    "back",
                    rx(
                        r"^(?:(?:go\s+)?back|go\s+back\s+a\s+page|(?:ir\s+)?atr[aá]s|vuelve\s+atr[aá]s|volver(?:\s+atr[aá]s)?|regresar)$",
                        true,
                    ),
                ),
                ("forward", rx(r"^(?:go\s+forward|(?:ir\s+)?adelante|avanzar)$", true)),
                (
                    "reload",
                    rx(
                        r"^(?:(?:reload|refresh)(?:\s+(?:the|this)\s+page)?|(?:recarga|recargar|actualiza|actualizar)(?:\s+(?:la|esta)\s+p[aá]gina)?)$",
                        true,
                    ),
                ),
                (
                    "new_tab",
                    rx(
                        r"^(?:(?:open\s+)?(?:a\s+)?new\s+tab|(?:abr[ea]\s+)?(?:una\s+)?nueva\s+pesta[nñ]a)$",
                        true,
                    ),
                ),
                ("undo", rx(r"^(?:undo(?:\s+(?:that|it|this))?|deshac(?:er|e)(?:\s+eso)?)$", true)),
            ]
        });
        for (name, re) in shortcuts {
            if re.is_search(&norm) {
                if BROWSER_ONLY.contains(name) && !is_browser(app) {
                    return None;
                }
                let mut it = Intent::new("press");
                it.keys = shortcut_keys(name, platform);
                return Some(it);
            }
        }
    }

    let article = ARTICLE.get_or_init(|| rx(r"^(a|an|the|my|some|this|that|new)\b", true));
    let tasky = TASKY.get_or_init(|| {
        rx(
            r"\b(and|then|in|into|on|onto|to|with|for|from|at|about|after|before|until|so|that|which|if)\b|[,;:!?]",
            true,
        )
    });

    if verb == "type" && !rest.is_empty() {
        let body = if let Some(q) = quoted(&rest) {
            q.to_string()
        } else {
            if article.is_search(&rest) || tasky.is_search(&rest) {
                return None;
            }
            rest
        };
        if body.is_empty() || len(&body) > MAX_TYPE_CHARS || body.contains('\n') || !is_printable(&body) {
            return None;
        }
        let mut it = Intent::new("type");
        it.text = body;
        return Some(it);
    }

    if verb == "open" && !rest.is_empty() {
        static OPEN_PREFIX: OnceLock<PyRe> = OnceLock::new();
        static OPEN_APP: OnceLock<PyRe> = OnceLock::new();
        static OPEN_FOLDER: OnceLock<PyRe> = OnceLock::new();
        let name_re = OPEN_NAME.get_or_init(|| rx(r"^[\w .'&+~/-]+$", false));
        let mut name = sub_first(OPEN_PREFIX.get_or_init(|| rx(r"^(the|my)\s+", true)), &rest, "");
        name = sub_first(
            OPEN_APP.get_or_init(|| rx(r"\s(app|application)$", true)),
            name.trim(),
            "",
        );
        name = sub_first(OPEN_FOLDER.get_or_init(|| rx(r"\sfolder$", true)), name.trim(), "");
        let name = name.trim().to_string();
        let name_low = lower(&name);
        if name.is_empty()
            || len(&name) > MAX_OPEN_CHARS
            || name.split_whitespace().count() > 4
            || !name_re.is_search(&name)
            || article.is_search(&name)
            || tasky.is_search(&name)
            || matches!(
                name_low.as_str(),
                "tab" | "window" | "it" | "this" | "that" | "up" | "a new tab" | "new tab"
            )
        {
            return None;
        }
        let mut it = Intent::new("open");
        it.text = name;
        return Some(it);
    }

    let scroll_re = SCROLL.get_or_init(|| {
        rx(
            r"^scroll\s+(up|down)(?:\s+(?:by\s+)?(\d{1,3})(?:\s+(?:times|notches|steps|lines))?|\s+(a\s+(?:little\s+)?bit|a\s+little|a\s+lot|more))?$",
            true,
        )
    });
    if let Some(m) = scroll_re.match_(&low) {
        let sign = if colleo_pycompat::re::group(&m, 1) == "down" {
            1
        } else {
            -1
        };
        let mut notches = DEFAULT_NOTCHES;
        let g2 = colleo_pycompat::re::group(&m, 2);
        let g3 = colleo_pycompat::re::group(&m, 3);
        if !g2.is_empty() {
            notches = g2.parse().unwrap_or(0);
            if !(1..=MAX_NOTCHES).contains(&notches) {
                return None;
            }
        } else if !g3.is_empty() {
            notches = if g3.contains("lot") {
                8
            } else if g3 == "more" {
                DEFAULT_NOTCHES
            } else {
                1
            };
        }
        let mut it = Intent::new("scroll");
        it.dy = sign * notches * NOTCH_PX;
        return Some(it);
    }

    let page_scroll_re = PAGE_SCROLL.get_or_init(|| {
        rx(
            r"^(?:scroll|go|move)\s+(up|down)\s+(?:by\s+)?(?:(half)\s+(?:a\s+|of\s+a\s+)?|(a|one|two|three|four|five|\d{1,2})\s+(?:full\s+|whole\s+|entire\s+)?)(?:page|screen)s?$",
            true,
        )
    });
    if let Some(m) = page_scroll_re.match_(&low) {
        let sign = if colleo_pycompat::re::group(&m, 1) == "down" {
            1.0
        } else {
            -1.0
        };
        let mut it = Intent::new("scroll");
        if !colleo_pycompat::re::group(&m, 2).is_empty() {
            it.pages = sign * 0.5;
            return Some(it);
        }
        let w = colleo_pycompat::re::group(&m, 3);
        let n = small_num(w).or_else(|| w.parse().ok()).unwrap_or(0);
        if !(1..=MAX_PAGES).contains(&n) {
            return None;
        }
        it.pages = sign * (n as f64);
        return Some(it);
    }

    let page_key_re = PAGE_KEY.get_or_init(|| rx(r"^page\s+(up|down)$", true));
    if let Some(m) = page_key_re.match_(&low) {
        let mut it = Intent::new("scroll");
        it.pages = if colleo_pycompat::re::group(&m, 1) == "down" {
            1.0
        } else {
            -1.0
        };
        return Some(it);
    }

    let another_re = ANOTHER_PAGE.get_or_init(|| {
        rx(
            r"^(?:another|one\s+more|next)\s+(?:full\s+)?(?:page|screen)$|^another(?:\s+one)?$",
            true,
        )
    });
    if another_re.is_search(&low) {
        if let (Some((t, dx, dy)), Some(now_t)) = (last_scroll, now)
            && (0.0..=REPEAT_WINDOW_S).contains(&(now_t - t))
            && (dx != 0 || dy != 0)
        {
            let mut it = Intent::new("repeat");
            it.dx = dx;
            it.dy = dy;
            return Some(it);
        }
        if low.starts_with("another") && !low.contains("page") && !low.contains("screen") {
            return None;
        }
        let mut it = Intent::new("scroll");
        it.pages = 1.0;
        return Some(it);
    }

    let tab_re = TAB.get_or_init(|| {
        rx(
            r"^(?:(?:go|switch)\s+to\s+)?(?:the\s+)?(next|previous|prev)\s+tab$",
            true,
        )
    });
    if let Some(m) = tab_re.match_(&low) {
        let mut it = Intent::new("press");
        it.keys = if colleo_pycompat::re::group(&m, 1) == "next" {
            vec!["control".into(), "tab".into()]
        } else {
            vec!["control".into(), "shift".into(), "tab".into()]
        };
        return Some(it);
    }

    let zoom_re = ZOOM.get_or_init(|| rx(r"^zoom\s+(in|out)$", true));
    if let Some(m) = zoom_re.match_(&low) {
        let sc = if is_macos(platform) { "cmd" } else { "control" };
        let key = if colleo_pycompat::re::group(&m, 1) == "in" {
            "="
        } else {
            "-"
        };
        let mut it = Intent::new("press");
        it.keys = vec![sc.into(), key.into()];
        return Some(it);
    }

    if verb == "press" && !rest.is_empty() {
        static PRESS_PREFIX: OnceLock<PyRe> = OnceLock::new();
        static PRESS_SUFFIX: OnceLock<PyRe> = OnceLock::new();
        let chord = sub_first(PRESS_PREFIX.get_or_init(|| rx(r"^(the\s+)", true)), &rest, "");
        let chord = sub_first(
            PRESS_SUFFIX.get_or_init(|| rx(r"\s(key|keys)$", true)),
            chord.trim(),
            "",
        );
        let replaced = chord.replace('+', " ");
        let words: Vec<&str> = replaced.split_whitespace().collect();
        if words.is_empty() || words.len() > 5 {
            return None;
        }
        let keys = parse_combo(&words.join("+"), false)?;
        let mut it = Intent::new("press");
        it.keys = keys;
        return Some(it);
    }

    let click_re = CLICK.get_or_init(|| rx(r"^(?:(double|right)[\s-]+)?click(?:\s+(?:here|there|it|that))?$", true));
    if let Some(m) = click_re.match_(&low) {
        let mut it = Intent::new("click");
        match colleo_pycompat::re::group(&m, 1) {
            "double" => it.count = 2,
            "right" => it.button = "right".into(),
            _ => {}
        }
        return Some(it);
    }

    let repeat_re = REPEAT.get_or_init(|| {
        rx(
            r"^(?:(again|once\s+more|one\s+more\s+time|keep\s+going|keep\s+scrolling|scroll\s+more|more)|((?:a\s+)?(?:little|tiny|bit|wee)(?:\s+bit)?\s+more))$",
            true,
        )
    });
    if let Some(m) = repeat_re.match_(&low)
        && let (Some((t, dx, dy)), Some(now_t)) = (last_scroll, now)
        && (0.0..=REPEAT_WINDOW_S).contains(&(now_t - t))
        && (dx != 0 || dy != 0)
    {
        let mut it = Intent::new("repeat");
        it.dx = dx;
        it.dy = dy;
        it.scale = if !colleo_pycompat::re::group(&m, 2).is_empty() {
            0.5
        } else {
            1.0
        };
        return Some(it);
    }
    None
}

fn scaled(v: i64, k: f64) -> i64 {
    if v == 0 {
        return 0;
    }
    let mag = 40i64.max(round((v.abs() as f64) * k));
    if v < 0 { -mag } else { mag }
}

pub fn plan(
    intent: &Intent,
    width: i64,
    height: i64,
    pointer: Option<(i64, i64)>,
) -> Result<Vec<String>, InstantError> {
    if width <= 0 || height <= 0 {
        return Err(InstantError("no screen frame yet".into()));
    }
    let ptr = pointer.filter(|&(x, y)| (0..width).contains(&x) && (0..height).contains(&y));
    let (x, y) = ptr.unwrap_or((width / 2, height / 2));
    match intent.kind.as_str() {
        "scroll" => {
            let dy = if intent.pages != 0.0 {
                let mag = NOTCH_PX.max(round(intent.pages.abs() * (height as f64) * PAGE_FRACTION));
                if intent.pages < 0.0 { -mag } else { mag }
            } else {
                intent.dy
            };
            Ok(vec![format!("scroll {x} {y} {} {dy}", intent.dx)])
        }
        "repeat" => Ok(vec![format!(
            "scroll {x} {y} {} {}",
            scaled(intent.dx, intent.scale),
            scaled(intent.dy, intent.scale)
        )]),
        "press" => Ok(vec![format!("press {}", intent.keys.join("+"))]),
        "type" => Ok(vec![format!("type {}", quote(&intent.text))]),
        "open" => {
            if let Some(err) = link_error(&intent.text) {
                return Err(InstantError(err.to_string()));
            }
            if len(&intent.text) > MAX_LINK_CHARS {
                return Err(InstantError(format!(
                    "open address exceeds {MAX_LINK_CHARS} characters"
                )));
            }
            Ok(vec![format!("open {}", quote(&intent.text))])
        }
        "click" => {
            if ptr.is_none() {
                return Err(InstantError(
                    "Point at what to click, then hold the talk keys and say “click”: the pointer is not over the screen Colleo sees.".into(),
                ));
            }
            if intent.count == 2 {
                Ok(vec![format!("double {x} {y}")])
            } else if intent.button == "right" {
                Ok(vec![format!("click {x} {y} right")])
            } else {
                Ok(vec![format!("click {x} {y}")])
            }
        }
        other => Err(InstantError(format!("unknown instant command {other:?}"))),
    }
}

pub fn pointer_in_frame(
    gx: f64,
    gy: f64,
    frame_w: i64,
    frame_h: i64,
    frame_meta: &Value,
    displays: &Value,
) -> Option<(i64, i64)> {
    if !gx.is_finite() || !gy.is_finite() {
        return None;
    }
    let (ox, oy, w_pt, h_pt) = if let Some(region) = frame_meta.get("region").and_then(Value::as_array)
        && region.len() == 4
        && region.iter().all(Value::is_number)
    {
        (
            region[0].as_f64()?,
            region[1].as_f64()?,
            region[2].as_f64()?,
            region[3].as_f64()?,
        )
    } else {
        let disp_key = frame_meta.get("display")?;
        let d = match disp_key {
            Value::String(s) => displays.get(s)?,
            Value::Number(n) => displays.get(n.to_string())?,
            _ => return None,
        };
        let origin = d.get("origin")?.as_array()?;
        (
            origin.first()?.as_f64()?,
            origin.get(1)?.as_f64()?,
            d.get("width_pt")?.as_f64()?,
            d.get("height_pt")?.as_f64()?,
        )
    };
    if w_pt <= 0.0 || h_pt <= 0.0 {
        return None;
    }
    let (lx, ly) = (gx - ox, gy - oy);
    if !(0.0 <= lx && lx < w_pt && 0.0 <= ly && ly < h_pt) {
        return None;
    }
    Some((
        (lx * (frame_w as f64) / w_pt) as i64,
        (ly * (frame_h as f64) / h_pt) as i64,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn everyday_and_browser_only_instant_commands() {
        let s = match_instant("Scroll down.", None, None, Some("macos"), Some("TextEdit")).unwrap();
        assert_eq!(plan(&s, 800, 600, None).unwrap(), vec!["scroll 400 300 0 360"]);
        let r = match_instant("again", Some((10.0, 0, 360)), Some(12.0), Some("macos"), None).unwrap();
        assert_eq!(plan(&r, 800, 600, None).unwrap(), vec!["scroll 400 300 0 360"]);
        assert!(match_instant("reload", None, None, Some("macos"), Some("TextEdit")).is_none());
        let rl = match_instant("reload", None, None, Some("macos"), Some("Safari")).unwrap();
        assert_eq!(plan(&rl, 800, 600, None).unwrap(), vec!["press cmd+r"]);
        let tab = match_instant("next tab", None, None, Some("macos"), Some("Safari")).unwrap();
        assert_eq!(plan(&tab, 800, 600, None).unwrap(), vec!["press control+tab"]);
        let url = match_instant("Open Amazon.com.", None, None, Some("macos"), None).unwrap();
        assert_eq!(plan(&url, 800, 600, None).unwrap(), vec!["open \"https://Amazon.com\""]);
        let p7 = match_instant("press 7", None, None, Some("macos"), Some("Calculator")).unwrap();
        assert_eq!(plan(&p7, 800, 600, None).unwrap(), vec!["press 7"]);
        assert!(match_instant("type a reply to Anna", None, None, Some("macos"), None).is_none());
        let hi = match_instant("type hello world", None, None, Some("macos"), None).unwrap();
        assert_eq!(plan(&hi, 800, 600, None).unwrap(), vec!["type \"hello world\""]);
    }
}

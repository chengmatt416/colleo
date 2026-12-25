//! Offline utterance router (stop / steer / queue / question / ignore / echo).
//! Port of `src/colleo/server/commander.py`.

use std::collections::HashSet;
use std::sync::OnceLock;

use regex::Regex;

pub const ECHO_WINDOW_S: f64 = 20.0;
pub const ECHO_OVERLAP: f64 = 0.8;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Route {
    pub kind: &'static str, // stop | steer | queue | question | ignore
    pub why: &'static str,  // words | fallback
    pub urgent: bool,
}

fn re_words() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"\w+").expect("regex"))
}

fn re_named() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"(?i)\bcol+[ei]+o\b").expect("regex"))
}

fn re_later() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:(?:and\s+)?(?:after (?:that|this|you(?:'re| are) done)|(?:when|once) (?:that|this|it|you)(?:'s| is|'re| are)? (?:done|finished|ready)|afterwards?|later|next task|new task|then also|después|ensuite|après ça|danach)\b|(?:之後|之后|完成後|完成后|做完|然後|然后|接著|接着|終わったら|その後|끝나면))",
        )
        .expect("regex")
    })
}

fn re_correction() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:(?:no|nope|not (?:that|this|the)|wait|actually|instead|rather|don'?t|do not|i mean(?:t)?|sorry|wrong|make (?:it|that)|non|nein)\b|(?:不是|不要|不對|不对|應該|应该|改成|換成|换成|違う|아니))",
        )
        .expect("regex")
    })
}

fn re_question() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:(?:what|what's|why|how|where|when|who|which|is (?:it|that|this)|are you|did you|have you|do you|does|can you tell|qué|por qué|quoi|pourquoi|warum)\b|(?:什麼|什么|為什麼|为什么|怎麼|怎么|哪|誰|谁|你在|何|なぜ|뭐|왜))",
        )
        .expect("regex")
    })
}

fn re_small_talk() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:(?:um+|uh+|hm+|mm+|oh|ah|ok(?:ay)?|yeah|yes|yep|right|well|so|cool|nice|great|good|thanks?(?: you)?|hello|hi|hey|嗯+|喔+|哦+|好|好的|謝謝|谢谢|對|对|是)[\s,.!?，。！？]*)+$",
        )
        .expect("regex")
    })
}

fn re_hang_up() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:(?:ok(?:ay)?|thanks?(?: you)?|please|and|now|col+[ei]+o)[\s,.!]*)*(?:hang up|end (?:the|this) call|(?:good)?bye(?: bye)?|掛斷|挂断|掛電話|挂电话|結束通話|结束通话|再見|再见)(?:[\s,.!]*(?:now|please|col+[ei]+o))*[\s.!。！]*$",
        )
        .expect("regex")
    })
}

fn words(text: &str) -> Vec<String> {
    let low = text.to_lowercase();
    re_words().find_iter(&low).map(|m| m.as_str().to_string()).collect()
}

pub fn is_stop(text: &str) -> bool {
    let clean = text
        .trim()
        .trim_matches(|c: char| ".,!?。！？、 ".contains(c))
        .to_lowercase();
    matches!(
        clean.as_str(),
        "stop"
            | "cancel"
            | "abort"
            | "halt"
            | "quit"
            | "never mind"
            | "nevermind"
            | "arrête"
            | "stopp"
            | "停止"
            | "停"
            | "取消"
            | "توقف"
    )
}

pub fn is_echo(text: &str, said: &[(f64, String)], now: f64) -> bool {
    let heard = words(text);
    if heard.len() < 3 {
        return false;
    }
    for (t, line) in said {
        if now - *t > ECHO_WINDOW_S {
            continue;
        }
        let spoken: HashSet<String> = words(line).into_iter().collect();
        if !spoken.is_empty() {
            let hits = heard.iter().filter(|w| spoken.contains(*w)).count();
            if (hits as f64) / (heard.len() as f64) >= ECHO_OVERLAP {
                return true;
            }
        }
    }
    false
}

pub fn by_words(text: &str) -> Option<Route> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Some(Route {
            kind: "ignore",
            why: "words",
            urgent: false,
        });
    }
    if is_stop(trimmed) {
        return Some(Route {
            kind: "stop",
            why: "words",
            urgent: true,
        });
    }
    let bare = re_named().replace_all(trimmed, "");
    let bare = bare.trim_matches(|c: char| " ,.!:;、，".contains(c));
    if re_later().is_match(bare) {
        return Some(Route {
            kind: "queue",
            why: "words",
            urgent: false,
        });
    }
    if re_correction().is_match(bare) {
        return Some(Route {
            kind: "steer",
            why: "words",
            urgent: true,
        });
    }
    None
}

pub fn small_talk(text: &str) -> bool {
    let t = text.trim();
    t.is_empty() || re_small_talk().is_match(t)
}

pub fn hangs_up(text: &str) -> bool {
    re_hang_up().is_match(text.trim())
}

pub fn fallback(text: &str, spoken: bool) -> Route {
    let bare = re_named().replace_all(text, "");
    let bare = bare.trim_matches(|c: char| " ,.!:;".contains(c));
    let named = re_named().is_match(text);
    if re_question().is_match(bare) && (named || !spoken || text.trim_end().ends_with(['?', '？'])) {
        return Route {
            kind: "question",
            why: "fallback",
            urgent: false,
        };
    }
    if spoken && !named {
        return Route {
            kind: "ignore",
            why: "fallback",
            urgent: false,
        };
    }
    Route {
        kind: "steer",
        why: "fallback",
        urgent: false,
    }
}

pub fn spoken_choice(text: &str, options: &[String]) -> Option<usize> {
    let ordinals: &[&[&str]] = &[
        &["1", "one", "first", "一", "第一", "第一個", "第一个"],
        &["2", "two", "second", "二", "兩", "两", "第二", "第二個", "第二个"],
        &["3", "three", "third", "三", "第三", "第三個", "第三个"],
        &["4", "four", "fourth", "四", "第四", "第四個", "第四个"],
    ];
    let filler: HashSet<&str> = [
        "option", "number", "the", "please", "choose", "pick", "go", "with", "選", "选",
    ]
    .into_iter()
    .collect();
    let w = words(text);
    let core: Vec<&str> = w.iter().map(String::as_str).filter(|s| !filler.contains(s)).collect();
    if core.len() <= 2 {
        let mut nums = HashSet::new();
        for (i, _) in options.iter().enumerate().take(4) {
            for c in &core {
                if ordinals[i].contains(c) {
                    nums.insert(i);
                }
            }
        }
        if nums.len() == 2 && core.last() == Some(&"one") {
            nums.remove(&0);
        }
        if nums.len() == 1 {
            return nums.into_iter().next().map(|i| i + 1);
        }
    }
    let said: HashSet<String> = w.into_iter().collect();
    let mut named = Vec::new();
    for (i, opt) in options.iter().enumerate() {
        let ow = words(opt);
        if !ow.is_empty() && ow.iter().all(|x| said.contains(x)) {
            named.push(i + 1);
        }
    }
    if named.len() == 1 {
        named.into_iter().next()
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn routes_stop_correction_queue_echo_and_choice() {
        assert_eq!(by_words("stop").unwrap().kind, "stop");
        assert_eq!(by_words("actually click the blue button").unwrap().kind, "steer");
        assert_eq!(by_words("after that open Notes").unwrap().kind, "queue");
        assert!(is_echo(
            "I clicked the save button",
            &[(10.0, "I clicked the save button for you".into())],
            12.0
        ));
        assert!(!is_echo(
            "I clicked the save button",
            &[(10.0, "I clicked the save button for you".into())],
            40.0
        ));
        assert_eq!(
            spoken_choice("the second one", &["Alpha".into(), "Beta".into()]),
            Some(2)
        );
    }
}

//! Unified `colleo` Rust brain CLI binary.
//! Replaces `python -m colleo.cli` with a single native binary for serving, CLI runs,
//! diagnostics, notes, catalogs, signed updates, MCP, browser/rooms checks, replay, and benchmarks.

mod mcp_srv;

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use colleo_brain_core::loop_engine::{LineEvent, PlannerLoop};
use colleo_config::Config;
use colleo_config::app_notes::AppNotes;
use colleo_config::sockets::cleanup_stale_control_sockets;
use colleo_providers::types::Message;
use colleo_providers::{accounts, catalog, update};
use colleo_server::Hub;
use colleo_server::protocol::TaskIdAllocator;
use colleo_server::session::{OutMsg, Session, detect_ram_gb};
use colleo_speed::{AdaptiveSettleDetector, SurfaceArbiter};
use serde_json::{Value, json};
use tokio::sync::{Mutex, mpsc};

const VERSION: &str = env!("CARGO_PKG_VERSION");

fn flag_val(args: &[String], name: &str) -> Option<String> {
    args.windows(2).find_map(|w| (w[0] == name).then(|| w[1].clone()))
}

fn has_flag(args: &[String], name: &str) -> bool {
    args.iter().any(|a| a == name)
}

fn usage() {
    eprintln!(
        "colleo {VERSION} (rust)\n\
         Usage:\n\
           colleo --version\n\
           colleo serve [--host 127.0.0.1] [--port 8765] [--app-provider SPEC] [--stt SPEC] [--stt-language CODE]\n\
           colleo run [--provider SPEC] [--decider SPEC] --text TEXT\n\
           colleo doctor [--json]\n\
           colleo notes [list | add APP LINE | remove APP | clear]\n\
           colleo models [--vendor openrouter|vercel] [--vision] [--tools] [--refresh] [--json]\n\
           colleo update [check | download --to DIR] [--current VER] [--platform PLAT] [--json]\n\
           colleo mcp [--http 127.0.0.1:8766]\n\
           colleo browser status\n\
           colleo rooms check HOST [--level closed|open|local] [--port 443] [--allow HOST]\n\
           colleo speech-model status\n\
           colleo replay FILE.jsonl\n\
           colleo bench scroll [--runs 20]"
    );
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() || has_flag(&args, "-h") || has_flag(&args, "--help") {
        usage();
        return;
    }
    if has_flag(&args, "--version") {
        println!("colleo {VERSION}");
        return;
    }
    let cmd = args[0].as_str();
    let rest = &args[1..];
    let code = match cmd {
        "serve" => cmd_serve(rest).await,
        "run" => cmd_run(rest).await,
        "doctor" => cmd_doctor(rest).await,
        "notes" => cmd_notes(rest),
        "models" => cmd_models(rest).await,
        "update" => cmd_update(rest).await,
        "mcp" => cmd_mcp(rest).await,
        "browser" => cmd_browser(rest),
        "rooms" => cmd_rooms(rest),
        "speech-model" => cmd_speech_model(),
        "replay" => cmd_replay(rest),
        "bench" => cmd_bench(rest).await,
        other => {
            eprintln!("unknown command: {other}");
            usage();
            2
        }
    };
    if code != 0 {
        std::process::exit(code);
    }
}

async fn cmd_serve(args: &[String]) -> i32 {
    let mut cfg = match Config::load(None) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("config error: {e}");
            return 1;
        }
    };
    let host = flag_val(args, "--host").unwrap_or_else(|| "127.0.0.1".into());
    let port: u16 = flag_val(args, "--port").and_then(|s| s.parse().ok()).unwrap_or(8765);
    if let Some(p) = flag_val(args, "--app-provider") {
        cfg.provider = p;
    }
    if let Some(s) = flag_val(args, "--stt") {
        cfg.stt = s;
        cfg.named.insert("stt".into());
    }
    if let Some(lang) = flag_val(args, "--stt-language") {
        cfg.stt_language = lang;
    }
    for note in colleo_config::egress::keep_local(&mut cfg) {
        eprintln!("note: {note}");
    }
    let exe = std::env::current_exe()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|_| "colleo".into());
    let bundled = if exe.contains("Colleo.app") {
        ", bundled in Colleo.app"
    } else {
        ""
    };
    eprintln!("brain runtime: {exe} (colleo {VERSION}, rust{bundled})");
    let hub = Arc::new(Hub::from_env(cfg));

    let exit_with_app = std::env::var("COLLEO_EXIT_WITH_APP").as_deref() == Ok("1");
    let shutdown = async move {
        #[cfg(unix)]
        let mut sigterm = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).ok();
        let term_fut = async {
            #[cfg(unix)]
            if let Some(ref mut s) = sigterm {
                s.recv().await;
            } else {
                std::future::pending::<()>().await;
            }
            #[cfg(not(unix))]
            std::future::pending::<()>().await;
        };
        if exit_with_app {
            let stdin_closed = tokio::spawn(async {
                use tokio::io::AsyncReadExt;
                let mut stdin = tokio::io::stdin();
                let mut buf = [0u8; 64];
                loop {
                    match stdin.read(&mut buf).await {
                        Ok(0) | Err(_) => break,
                        Ok(_) => {}
                    }
                }
            });
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {}
                _ = term_fut => {}
                _ = stdin_closed => {}
            }
        } else {
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {}
                _ = term_fut => {}
            }
        }
    };

    if let Err(e) = hub.serve(&host, port, shutdown).await {
        eprintln!("server error: {e}");
        return 1;
    }
    0
}

async fn cmd_run(args: &[String]) -> i32 {
    let mut cfg = match Config::load(None) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("config error: {e}");
            return 1;
        }
    };
    if let Some(p) = flag_val(args, "--provider") {
        cfg.provider = p;
    }
    if let Some(d) = flag_val(args, "--decider") {
        cfg.decider = d;
    }
    let text = flag_val(args, "--text").unwrap_or_default();
    if text.trim().is_empty() {
        eprintln!("--text is required");
        return 2;
    }
    let provider = match colleo_providers::sse::create(&cfg.provider, &cfg) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("provider error: {e}");
            return 1;
        }
    };
    let planner = PlannerLoop::new(&cfg, AdaptiveSettleDetector::fast_scroll_default());
    let msgs = vec![
        Message {
            role: "system".into(),
            content: "You are Colleo, a computer assistant.".into(),
        },
        Message {
            role: "user".into(),
            content: text,
        },
    ];
    let elems = colleo_lines::Elements::default();
    let res = planner
        .run_turn(
            &provider,
            &msgs,
            &[],
            &elems,
            &mut |ev| match ev {
                LineEvent::Feedback(m) => println!("say: {m}"),
                LineEvent::Command(c) => println!("cmd: {}", c.raw),
                LineEvent::Rejected { line, reason } => eprintln!("rejected: {line} ({reason})"),
                LineEvent::Done(s) => println!("done: {s}"),
            },
            &mut || (0, 0.0),
        )
        .await;
    match res {
        Ok(out) => {
            println!(
                "ok: {} command(s), settled {:.1} ms",
                out.commands.len(),
                out.settled_ms
            );
            0
        }
        Err(e) => {
            eprintln!("run failed: {e}");
            1
        }
    }
}

async fn cmd_doctor(args: &[String]) -> i32 {
    let cfg = match Config::load(None) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("config error: {e}");
            return 1;
        }
    };
    let ram_gb = detect_ram_gb();
    let browser = colleo_browser::select_engine(&cfg, ram_gb, colleo_browser::engine::default_home());
    let found_clis = accounts::detect_all().await;
    let data_dir = PathBuf::from(&cfg.data_dir);
    let data_lines = colleo_storage::datadir::report(&data_dir);
    let sock_dir = colleo_server::hub::control_socket_dir();
    let stale_sockets = cleanup_stale_control_sockets(&sock_dir);

    let key_vendors = ["openrouter", "openai", "anthropic", "gemini", "deepseek", "vercel"];
    let mut keys = Vec::new();
    for v in key_vendors {
        let src = cfg.api_key_source(v);
        keys.push(json!({ "vendor": v, "configured": src.is_some(), "source": src }));
    }

    if has_flag(args, "--json") {
        let out = json!({
            "version": VERSION,
            "runtime": "rust",
            "ram_gb": ram_gb,
            "provider": cfg.provider,
            "decider": cfg.decider,
            "stt": cfg.stt,
            "screen_rest_s": cfg.screen_rest_s,
            "browser_engine": browser.engine,
            "browser_reason": browser.reason,
            "stale_sockets_cleaned": stale_sockets,
            "keys": keys,
            "accounts": found_clis,
            "data_report": data_lines,
        });
        println!("{out}");
        return 0;
    }

    println!("Colleo {VERSION} (rust brain)");
    println!("  RAM:            {ram_gb} GB");
    println!("  Provider:       {}", cfg.provider);
    println!("  Decider:        {}", cfg.decider);
    println!("  STT:            {}", cfg.stt);
    println!("  Screen rest:    {:.1} s", cfg.screen_rest_s);
    println!("  Browser engine: {} ({})", browser.engine, browser.reason);
    println!("  Control socks:  cleaned {stale_sockets} stale socket(s)");
    println!("\nAPI keys (sources only, never values):");
    for k in &keys {
        let status = k["source"].as_str().unwrap_or("not set");
        println!("  {:12} {status}", k["vendor"].as_str().unwrap_or(""));
    }
    println!("\nSigned-in CLIs:");
    for line in accounts::summary(&found_clis) {
        println!("  {line}");
    }
    for line in data_lines {
        println!("{line}");
    }
    0
}

fn cmd_notes(args: &[String]) -> i32 {
    let cfg = match Config::load(None) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("config error: {e}");
            return 1;
        }
    };
    let notes = AppNotes::in_data_dir(Path::new(&cfg.data_dir));
    let sub = args.first().map(String::as_str).unwrap_or("list");
    match sub {
        "list" => match notes.all() {
            Ok(all) if all.is_empty() => {
                println!("No per-app notes stored.");
                0
            }
            Ok(all) => {
                for (app, lines) in all {
                    println!("{app}:");
                    for l in lines {
                        println!("  - {l}");
                    }
                }
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        "add" if args.len() >= 3 => {
            let line = args[2..].join(" ");
            match notes.add(&args[1], &line) {
                Ok(()) => 0,
                Err(e) => {
                    eprintln!("{e}");
                    1
                }
            }
        }
        "remove" if args.len() >= 2 => match notes.remove(&args[1]) {
            Ok(true) => {
                println!("Removed notes for {}.", args[1]);
                0
            }
            Ok(false) => {
                println!("No notes for {}.", args[1]);
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        "clear" => match notes.clear() {
            Ok(()) => {
                println!("Cleared all per-app notes.");
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        _ => {
            eprintln!("usage: colleo notes [list | add APP LINE | remove APP | clear]");
            2
        }
    }
}

async fn cmd_models(args: &[String]) -> i32 {
    let cfg = match Config::load(None) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("config error: {e}");
            return 1;
        }
    };
    let vendor = flag_val(args, "--vendor").unwrap_or_else(|| "openrouter".into());
    let refresh = has_flag(args, "--refresh");
    let vision = has_flag(args, "--vision");
    let tools = has_flag(args, "--tools");
    match catalog::load(&vendor, &cfg, refresh, None).await {
        Ok(cat) => {
            let filtered = cat.filtered(vision, tools);
            if has_flag(args, "--json") {
                println!("{}", cat.to_json(&filtered));
            } else {
                println!("{} ({} models, source: {})", cat.vendor, filtered.len(), cat.source);
                for m in filtered.iter().take(40) {
                    println!("  {}  [vision={} tools={}]", m.id, m.vision, m.tools);
                }
            }
            0
        }
        Err(e) => {
            eprintln!("{e}");
            1
        }
    }
}

async fn cmd_update(args: &[String]) -> i32 {
    let sub = args.first().map(String::as_str).unwrap_or("check");
    let current = flag_val(args, "--current").unwrap_or_else(|| VERSION.into());
    let plat = flag_val(args, "--platform");
    let feed = match update::Feed::from_env() {
        Ok(f) => f,
        Err(e) => {
            let out = json!({ "status": "error", "current": current, "error": e.0 });
            println!("{out}");
            return 1;
        }
    };
    let res = match sub {
        "check" => update::check(&current, plat.as_deref(), &feed, Duration::from_secs(10)).await,
        "download" => {
            let Some(to) = flag_val(args, "--to") else {
                eprintln!("--to DIR is required");
                return 2;
            };
            update::download(
                &current,
                Path::new(&to),
                plat.as_deref(),
                &feed,
                Duration::from_secs(30),
            )
            .await
        }
        _ => {
            eprintln!("usage: colleo update [check | download --to DIR]");
            return 2;
        }
    };
    match res {
        Ok(val) => {
            println!("{val}");
            0
        }
        Err(e) => {
            let out =
                json!({ "status": "error", "current": current, "error": e.0, "releases_url": feed.releases_page() });
            println!("{out}");
            1
        }
    }
}

async fn cmd_mcp(args: &[String]) -> i32 {
    let res = if let Some(addr) = flag_val(args, "--http") {
        mcp_srv::serve_http(&addr).await
    } else {
        mcp_srv::serve_stdio().await
    };
    match res {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("mcp error: {e}");
            1
        }
    }
}

fn cmd_browser(args: &[String]) -> i32 {
    let cfg = Config::load(None).unwrap_or_default();
    let ram = detect_ram_gb();
    let sel = colleo_browser::select_engine(&cfg, ram, colleo_browser::engine::default_home());
    let _ = args;
    println!(
        "{}",
        json!({ "engine": sel.engine, "reason": sel.reason, "root": sel.root.display().to_string() })
    );
    0
}

fn cmd_rooms(args: &[String]) -> i32 {
    let sub = args.first().map(String::as_str).unwrap_or("help");
    if sub != "check" || args.len() < 2 {
        eprintln!("usage: colleo rooms check HOST [--level closed|open|local] [--port 443] [--allow HOST]");
        return 2;
    }
    let host = &args[1];
    let level = flag_val(args, "--level").unwrap_or_else(|| colleo_rooms::CLOSED.into());
    let port: u16 = flag_val(args, "--port").and_then(|s| s.parse().ok()).unwrap_or(443);
    let mut allowed = HashSet::new();
    for w in args.windows(2) {
        if w[0] == "--allow" {
            allowed.insert(w[1].clone());
        }
    }
    match colleo_rooms::check_allowed(&level, host, port, &allowed) {
        Ok(()) => {
            println!("allowed");
            0
        }
        Err(why) => {
            println!("blocked: {why}");
            1
        }
    }
}

fn cmd_speech_model() -> i32 {
    let cfg = Config::load(None).unwrap_or_default();
    println!(
        "{}",
        json!({
            "stt": cfg.stt,
            "voice_local": colleo_config::egress::stt_is_local(&cfg.stt, &cfg),
            "local_stt_feature": cfg!(feature = "local-stt"),
        })
    );
    0
}

fn cmd_replay(args: &[String]) -> i32 {
    let Some(file) = args.first() else {
        eprintln!("usage: colleo replay FILE.jsonl");
        return 2;
    };
    let Ok(text) = fs::read_to_string(file) else {
        eprintln!("cannot read {file}");
        return 1;
    };
    let mut count = 0usize;
    for line in text.lines() {
        if let Ok(v) = serde_json::from_str::<Value>(line) {
            count += 1;
            println!(
                "{:4}  {}  {}",
                count,
                v.get("event").and_then(Value::as_str).unwrap_or("event"),
                v.get("status").and_then(Value::as_str).unwrap_or("")
            );
        }
    }
    println!("total events: {count}");
    0
}

async fn cmd_bench(args: &[String]) -> i32 {
    let runs: usize = flag_val(args, "--runs")
        .and_then(|s| s.parse().ok())
        .unwrap_or(20)
        .max(1);
    let rt = colleo_config::RuntimeConfig {
        raw: serde_json::from_str(include_str!("../../../../config/runtime_config.default.json"))
            .expect("valid default runtime config"),
        source_path: PathBuf::from("embedded:runtime_config.default.json"),
    };
    let mut feedback_ms = Vec::with_capacity(runs);
    let mut dispatch_ms = Vec::with_capacity(runs);
    for _ in 0..runs {
        let (tx, mut rx) = mpsc::unbounded_channel();
        let sess = Arc::new(Mutex::new(Session::new(
            Config::default(),
            tx,
            Arc::new(TaskIdAllocator::new_process_block()),
            Arc::new(Mutex::new(SurfaceArbiter::new(rt.clone()))),
            true,
            None,
        )));
        {
            let mut s = sess.lock().await;
            s.modes.insert("background".into());
            s.mode = "background".into();
            s.request_pointer = Some((400.0, 300.0));
        }
        let t0 = Instant::now();
        {
            let mut s = sess.lock().await;
            let _ = s.try_instant("scroll down", true, &sess);
        }
        let total = t0.elapsed().as_secs_f64() * 1000.0;
        let mut saw_fb = false;
        let mut saw_cmd = false;
        while let Ok(OutMsg::Text(t)) = rx.try_recv() {
            if t.contains("computer.safety.started") {
                saw_fb = true;
            }
            if t.contains("computer.commands") {
                saw_cmd = true;
            }
        }
        if saw_fb {
            feedback_ms.push(total);
        }
        if saw_cmd {
            dispatch_ms.push(total);
        }
    }
    feedback_ms.sort_by(f64::total_cmp);
    dispatch_ms.sort_by(f64::total_cmp);
    let med = |v: &[f64]| v.get(v.len() / 2).copied().unwrap_or(0.0);
    println!(
        "{}",
        json!({
            "bench": "rust-instant-scroll",
            "runs": runs,
            "feedback_median_ms": (med(&feedback_ms) * 1000.0).round() / 1000.0,
            "dispatch_median_ms": (med(&dispatch_ms) * 1000.0).round() / 1000.0,
            "p95_ms": (dispatch_ms.get((dispatch_ms.len() * 95) / 100).copied().unwrap_or(0.0) * 1000.0).round() / 1000.0,
        })
    );
    0
}

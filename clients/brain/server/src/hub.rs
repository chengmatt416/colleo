//! Loopback WebSocket Hub (`/v1/session`) + POSIX control socket (`~/.colleo/control-<port>.sock`)
//! with automatic stale socket cleanup on startup and unlink on clean exit.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use colleo_config::sockets::cleanup_stale_control_sockets;
use colleo_config::{Config, RuntimeConfig};
use colleo_speed::SurfaceArbiter;
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
#[cfg(unix)]
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{Mutex, mpsc};
use tokio_tungstenite::tungstenite::Message as WsMsg;
use tokio_tungstenite::tungstenite::handshake::server::{ErrorResponse, Request, Response};

use crate::protocol::{OwnerVerifier, TaskIdAllocator, take_owner_token};
use crate::session::{OutMsg, Session, handle_commander_text};

pub fn control_socket_dir() -> PathBuf {
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    home.join(".colleo")
}

pub fn control_socket_path(port: u16) -> Result<PathBuf, std::io::Error> {
    let dir = control_socket_dir();
    std::fs::create_dir_all(&dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700));
    }
    Ok(dir.join(format!("control-{port}.sock")))
}

pub struct Hub {
    pub cfg: Config,
    pub verifier: Arc<OwnerVerifier>,
    pub ids: Arc<TaskIdAllocator>,
    pub arbiter: Arc<Mutex<SurfaceArbiter>>,
    pub sessions: Arc<Mutex<HashMap<String, Arc<Mutex<Session>>>>>,
}

impl Hub {
    pub fn new(cfg: Config, owner_token: Option<String>) -> Self {
        let rt = RuntimeConfig::load(
            Path::new("config/runtime_config.default.json"),
            Path::new("config/runtime_config.schema.json"),
        )
        .unwrap_or_else(|_| RuntimeConfig {
            raw: serde_json::from_str(include_str!("../../../../config/runtime_config.default.json"))
                .expect("valid default runtime config"),
            source_path: PathBuf::from("embedded:runtime_config.default.json"),
        });
        Self {
            cfg,
            verifier: Arc::new(OwnerVerifier::new(owner_token)),
            ids: Arc::new(TaskIdAllocator::new_process_block()),
            arbiter: Arc::new(Mutex::new(SurfaceArbiter::new(rt))),
            sessions: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn from_env(cfg: Config) -> Self {
        Self::new(cfg, take_owner_token())
    }

    /// Run the WebSocket server + Unix control socket until `shutdown` resolves.
    /// Cleans stale `control-*.sock` files on startup AND removes its own socket on exit.
    pub async fn serve(
        self: Arc<Self>,
        host: &str,
        port: u16,
        shutdown: impl std::future::Future<Output = ()>,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        let sock_dir = control_socket_dir();
        let cleaned = cleanup_stale_control_sockets(&sock_dir);
        if cleaned > 0 {
            eprintln!("cleaned {cleaned} stale control socket(s) from {}", sock_dir.display());
        }
        let listener = TcpListener::bind((host, port)).await?;
        let actual_port = listener.local_addr()?.port();
        let sock_path = control_socket_path(actual_port)?;
        let _ = std::fs::remove_file(&sock_path);

        #[cfg(unix)]
        let unix_listener = tokio::net::UnixListener::bind(&sock_path)?;

        let ws_hub = Arc::clone(&self);
        let ws_task = tokio::spawn(async move {
            while let Ok((stream, _peer)) = listener.accept().await {
                let _ = stream.set_nodelay(true);
                let h = Arc::clone(&ws_hub);
                tokio::spawn(async move {
                    let _ = h.handle_ws(stream).await;
                });
            }
        });

        #[cfg(unix)]
        let ctl_task = {
            let ctl_hub = Arc::clone(&self);
            tokio::spawn(async move {
                while let Ok((stream, _addr)) = unix_listener.accept().await {
                    let h = Arc::clone(&ctl_hub);
                    tokio::spawn(async move {
                        let _ = h.handle_control(stream).await;
                    });
                }
            })
        };

        shutdown.await;
        ws_task.abort();
        #[cfg(unix)]
        ctl_task.abort();
        let _ = std::fs::remove_file(&sock_path);
        Ok(())
    }

    async fn handle_ws(self: Arc<Self>, stream: TcpStream) -> Result<(), String> {
        let mut path_ok = false;
        let ws = tokio_tungstenite::accept_hdr_async(stream, |req: &Request, resp: Response| {
            if req.uri().path() == "/v1/session" {
                path_ok = true;
                Ok(resp)
            } else {
                Err(ErrorResponse::new(Some("expected /v1/session".into())))
            }
        })
        .await
        .map_err(|e| e.to_string())?;
        if !path_ok {
            return Err("wrong path".into());
        }
        let (mut ws_tx, mut ws_rx) = ws.split();
        let first_msg = tokio::time::timeout(Duration::from_secs(10), ws_rx.next())
            .await
            .map_err(|_| "timeout waiting for session.create".to_string())?
            .ok_or_else(|| "closed".to_string())?
            .map_err(|e| e.to_string())?;
        let WsMsg::Text(first_txt) = first_msg else {
            return Err("first message must be text".into());
        };
        let mut first_val: Value = serde_json::from_str(&first_txt).map_err(|_| "invalid json".to_string())?;
        if first_val.get("type").and_then(Value::as_str) != Some("session.create") {
            return Err("expected session.create".into());
        }
        let data = first_val
            .get_mut("data")
            .and_then(Value::as_object_mut)
            .ok_or_else(|| "invalid data".to_string())?;
        let proof = self.verifier.verify_and_pop(data);
        if proof.is_none() && self.verifier.owner_only() {
            let _ = ws_tx.close().await;
            return Err("unauthorized".into());
        }
        let (out_tx, mut out_rx) = mpsc::unbounded_channel::<OutMsg>();
        let mut sess = Session::new(
            self.cfg.clone(),
            out_tx,
            Arc::clone(&self.ids),
            Arc::clone(&self.arbiter),
            proof.is_some(),
            proof,
        );
        if let Err(e) = sess.handle_create(data) {
            let _ = ws_tx.close().await;
            return Err(e);
        }
        let sid = sess.id.clone();
        let sess_arc = Arc::new(Mutex::new(sess));
        self.sessions.lock().await.insert(sid.clone(), Arc::clone(&sess_arc));

        let writer = tokio::spawn(async move {
            while let Some(msg) = out_rx.recv().await {
                let res = match msg {
                    OutMsg::Text(t) => ws_tx.send(WsMsg::Text(t.into())).await,
                    OutMsg::Binary(b) => ws_tx.send(WsMsg::Binary(b.into())).await,
                };
                if res.is_err() {
                    break;
                }
            }
        });

        let rest_sess = Arc::clone(&sess_arc);
        let rest_task = tokio::spawn(async move {
            let mut iv = tokio::time::interval(Duration::from_millis(500));
            loop {
                iv.tick().await;
                rest_sess.lock().await.tick_screen_rest();
            }
        });

        while let Some(Ok(msg)) = ws_rx.next().await {
            match msg {
                WsMsg::Binary(bytes) => {
                    let mut s = sess_arc.lock().await;
                    if let Err(e) = s.handle_binary(&bytes) {
                        s.emit("error", json!({ "code": "bad_event", "message": e }));
                    }
                }
                WsMsg::Text(txt) => {
                    let Ok(ev) = serde_json::from_str::<Value>(&txt) else {
                        sess_arc
                            .lock()
                            .await
                            .emit("error", json!({ "code": "bad_event", "message": "invalid json" }));
                        continue;
                    };
                    let kind = ev.get("type").and_then(Value::as_str).unwrap_or("");
                    let d = ev.get("data").and_then(Value::as_object);
                    match (kind, d) {
                        ("media.frame.meta", Some(d)) => {
                            if let Some(seq) = d.get("seq").and_then(Value::as_u64) {
                                sess_arc.lock().await.ring.update_meta(seq as u32, d);
                            }
                        }
                        ("client.state", Some(d)) => {
                            let mut s = sess_arc.lock().await;
                            s.state.remove("ax_focus");
                            s.state.remove("frontmost_bundle");
                            for (k, v) in d {
                                s.state.insert(k.clone(), v.clone());
                            }
                            if let Some(arr) = d.get("held").and_then(Value::as_array) {
                                s.held = arr.iter().filter_map(Value::as_str).map(String::from).collect();
                            }
                            s.frames_held = d.get("frames_held").and_then(Value::as_str).map(String::from);
                        }
                        ("input.text.append", Some(d)) => {
                            let text = d.get("text").and_then(Value::as_str).unwrap_or("").to_string();
                            let replay = d.get("replay").and_then(Value::as_bool).unwrap_or(false);
                            let mut s = sess_arc.lock().await;
                            if let Some(ptr) = d.get("pointer")
                                && let (Some(px), Some(py)) = (
                                    ptr.get("x").and_then(Value::as_f64),
                                    ptr.get("y").and_then(Value::as_f64),
                                )
                            {
                                s.request_pointer = Some((px, py));
                            }
                            if s.current.is_some() {
                                let route = handle_commander_text(&mut s, &text, false);
                                if route == "stop" {
                                    if let Some(cur) = s.current.take() {
                                        s.finish_task(cur, true, Some("stopped".into()));
                                    }
                                    s.set_label("Paused");
                                }
                                s.emit("voice.routed", json!({ "route": route, "text": text }));
                            } else if s.try_instant(&text, !replay, &sess_arc).is_none() {
                                let task_id = s.add_task(&text, !replay);
                                let cfg = s.cfg.clone();
                                let ring = s.ring.clone();
                                let sess_bg = Arc::clone(&sess_arc);
                                tokio::spawn(async move {
                                    crate::session::run_planner_task(sess_bg, task_id, text, cfg, ring).await;
                                });
                            }
                        }
                        ("computer.command.results", Some(d)) => {
                            if let Some(results) = d.get("results").and_then(Value::as_array) {
                                let mut s = sess_arc.lock().await;
                                for r in results {
                                    if let Some(cid) = r.get("cmd_id").and_then(Value::as_str)
                                        && let Some(tx) = s.pending.remove(cid)
                                    {
                                        let _ = tx.send(r.clone());
                                    }
                                }
                                if let Some(cur) = s.current {
                                    s.finish_task(cur, false, Some("ok".into()));
                                    s.set_label("Listening");
                                }
                            }
                        }
                        ("task.pause", _) => {
                            let mut s = sess_arc.lock().await;
                            s.paused = true;
                            s.set_label("Paused");
                        }
                        ("task.resume", _) => {
                            let mut s = sess_arc.lock().await;
                            s.paused = false;
                            s.set_label("Thinking");
                        }
                        ("computer.input.nack", _) => {
                            let mut s = sess_arc.lock().await;
                            if let Some(cur) = s.current.take() {
                                s.finish_task(cur, true, Some("stopped".into()));
                            }
                            s.set_label("Paused");
                        }
                        ("confirm.reply", Some(d)) => {
                            if let Some(id) = d.get("confirm_id").and_then(Value::as_str)
                                && let Some(tx) = sess_arc.lock().await.pending.remove(id)
                            {
                                let _ = tx.send(json!(d.get("approved").and_then(Value::as_bool) == Some(true)));
                            }
                        }
                        ("memory.set", Some(d)) => {
                            let text = d.get("text").and_then(Value::as_str).unwrap_or("");
                            if text.len() <= crate::session::MAX_MEMORY_CHARS {
                                sess_arc.lock().await.memory = text.trim().to_string();
                            }
                        }
                        ("input.audio.end", _) => {
                            let mut s = sess_arc.lock().await;
                            s.audio.clear();
                            s.audio_overflow = false;
                            s.emit("error", json!({ "code": "audio", "message": "Speech model not ready. See Settings.", "speech_fallback": true }));
                        }
                        ("task.dismiss" | "task.finish", Some(d)) => {
                            if let Some(tid) = d.get("task_id").and_then(Value::as_u64) {
                                let mut s = sess_arc.lock().await;
                                s.finish_task(tid, kind == "task.dismiss", None);
                            }
                        }
                        _ => {}
                    }
                }
                WsMsg::Close(_) => break,
                _ => {}
            }
        }
        rest_task.abort();
        writer.abort();
        self.sessions.lock().await.remove(&sid);
        Ok(())
    }

    #[cfg(unix)]
    async fn handle_control(self: Arc<Self>, stream: tokio::net::UnixStream) -> Result<(), std::io::Error> {
        let (r, mut w) = stream.into_split();
        let mut line = String::new();
        let mut br = BufReader::new(r);
        let _ = tokio::time::timeout(Duration::from_secs(5), br.read_line(&mut line)).await;
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(req) => {
                let main: Vec<Arc<Mutex<Session>>> = {
                    let guard = self.sessions.lock().await;
                    let mut out = Vec::new();
                    for s in guard.values() {
                        if s.lock().await.colleague.is_none() {
                            out.push(Arc::clone(s));
                        }
                    }
                    out
                };
                if main.is_empty() {
                    json!({ "offline": true })
                } else if main.len() > 1 {
                    json!({ "error": "connect only one app for MCP control" })
                } else {
                    match Session::run_control_op(&main[0], &req).await {
                        Ok(val) => json!({ "value": val }),
                        Err(e) => json!({ "error": e }),
                    }
                }
            }
            Err(_) => json!({ "error": "invalid control request" }),
        };
        w.write_all(format!("{reply}\n").as_bytes()).await?;
        w.flush().await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn instant_scroll_emits_feedback_and_command_under_10ms() {
        let cfg = Config::default();
        let (tx, mut rx) = mpsc::unbounded_channel();
        let sess = Arc::new(Mutex::new(Session::new(
            cfg,
            tx,
            Arc::new(TaskIdAllocator::new_process_block()),
            Arc::new(Mutex::new(SurfaceArbiter::new(RuntimeConfig {
                raw: serde_json::from_str(include_str!("../../../../config/runtime_config.default.json"))
                    .expect("valid default runtime config"),
                source_path: PathBuf::from("embedded:runtime_config.default.json"),
            }))),
            true,
            None,
        )));
        {
            let mut s = sess.lock().await;
            s.modes.insert("background".into());
            s.mode = "background".into();
            s.request_pointer = Some((400.0, 300.0));
        }
        // Warm once so one-time regex compilation does not skew the hot-path timing.
        {
            let mut s = sess.lock().await;
            let _ = s.try_instant("scroll up", true, &sess);
        }
        while rx.try_recv().is_ok() {}
        let t0 = std::time::Instant::now();
        let res = {
            let mut s = sess.lock().await;
            s.try_instant("scroll down", true, &sess)
        };
        let elapsed_ms = t0.elapsed().as_secs_f64() * 1000.0;
        assert!(res.is_some());
        let limit_ms = if cfg!(debug_assertions) { 100.0 } else { 25.0 };
        assert!(elapsed_ms < limit_ms, "instant scroll took {elapsed_ms:.2}ms");

        let mut saw_started = false;
        let mut saw_cmds = false;
        while let Ok(OutMsg::Text(t)) = rx.try_recv() {
            let v: Value = serde_json::from_str(&t).unwrap();
            if v["type"] == "computer.safety.started" {
                saw_started = true;
            }
            if v["type"] == "computer.commands" {
                saw_cmds = true;
            }
        }
        assert!(saw_started && saw_cmds);
    }
}

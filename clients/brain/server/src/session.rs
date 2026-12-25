//! WebSocket session state machine wired directly into `colleo-gate`, `colleo-lines`,
//! `colleo-speed`, `colleo-storage`, `colleo-providers`, `colleo-brain-core`, and `colleo-audio`.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::sync::Arc;
use std::time::{Duration, Instant};

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use colleo_brain_core::image_ops::{crop_png, frame_moved, validate_jpeg};
use colleo_brain_core::loop_engine::{LineEvent, PlannerLoop};
use colleo_config::{Config, RuntimeConfig};
use colleo_gate::rules::{Action, Rules};
use colleo_lines::instant::{match_instant, plan as plan_instant, pointer_in_frame};
use colleo_lines::{LineParser, Parsed};
use colleo_providers::decide::decide;
use colleo_providers::types::{Frame as ProviderFrame, Message as ProviderMessage};
use colleo_speed::{AdaptiveSettleDetector, SurfaceArbiter};
use serde_json::{Value, json};
use tokio::sync::{Mutex, mpsc, oneshot};

use crate::commander;
use crate::dispatch::{
    ELEMENT_REF_VERBS, GUIDE_VERBS, MUTATING_VERBS, assess_command, is_stale, platform_of, target_of, type_too_long,
};
use crate::protocol::{
    MEDIA_FRAME, MEDIA_MIC_PCM, MEDIA_PHONE_VIDEO, TaskIdAllocator, make_event, unpack_media_header,
};
use crate::ring::{FrameRing, MediaFrame};
use crate::screen::ScreenRest;

pub const MAX_TALK_BYTES: usize = 24_000 * 2 * 120;
pub const MAX_QUEUED: usize = 8;
pub const MAX_MEMORY_CHARS: usize = 2_000;
const MODES: &[&str] = &["dry-run", "background", "drive", "guide"];

#[derive(Debug, Clone)]
pub enum OutMsg {
    Text(String),
    Binary(Vec<u8>),
}

#[derive(Debug, Clone)]
pub struct SessionTask {
    pub id: u64,
    pub title: String,
    pub status: String, // pending | active | done
    pub stopped: bool,
    pub user_origin: bool,
    pub notes: Vec<String>,
}

impl SessionTask {
    pub fn describe(&self) -> Value {
        let state = if self.stopped { "stopped" } else { &self.status };
        json!({
            "task_id": self.id,
            "title": self.title,
            "state": state,
            "notes": self.notes,
            "origin": if self.user_origin { "user" } else { "model" },
        })
    }
}

pub struct Session {
    pub id: String,
    pub cfg: Config,
    pub owner: bool,
    pub owner_proof: Option<String>,
    pub tx: mpsc::UnboundedSender<OutMsg>,
    pub ring: FrameRing,
    pub clock_start: Instant,
    pub ids: Arc<TaskIdAllocator>,
    pub arbiter: Arc<Mutex<SurfaceArbiter>>,

    pub mode: String,
    pub modes: HashSet<String>,
    pub consent: bool,
    pub confirmations: bool,
    pub platform: Option<String>,
    pub target_app: Option<String>,
    pub capture_mode: String,
    pub capabilities: HashSet<String>,
    pub display: u32,
    pub displays: BTreeMap<u32, Value>,
    pub state: serde_json::Map<String, Value>,
    pub held: Vec<String>,
    pub frames_held: Option<String>,
    pub status: String,
    pub serial: u64,
    pub cmd_id: Option<String>,
    pub current: Option<u64>,
    pub tasks: BTreeMap<u64, SessionTask>,
    pub queued: VecDeque<u64>,
    pub paused: bool,
    pub stopping: bool,
    pub memory: String,
    pub last_scroll: Option<(f64, i64, i64)>,
    pub request_pointer: Option<(f64, f64)>,
    pub audio: Vec<u8>,
    pub audio_overflow: bool,
    pub said_lines: VecDeque<(f64, String)>,
    pub pending: HashMap<String, oneshot::Sender<Value>>,
    pub rules: Rules,
    pub screen: ScreenRest,
    pub colleague: Option<String>,
}

impl Session {
    pub fn new(
        cfg: Config,
        tx: mpsc::UnboundedSender<OutMsg>,
        ids: Arc<TaskIdAllocator>,
        arbiter: Arc<Mutex<SurfaceArbiter>>,
        owner: bool,
        owner_proof: Option<String>,
    ) -> Self {
        let mut sid = [0u8; 16];
        let _ = getrandom::fill(&mut sid);
        let confirmations = cfg.confirmations;
        let rest_s = cfg.screen_rest_s;
        Self {
            id: format!("s_{}", hex::encode(sid)),
            cfg,
            owner,
            owner_proof,
            tx,
            ring: FrameRing::new(8),
            clock_start: Instant::now(),
            ids,
            arbiter,
            mode: "dry-run".into(),
            modes: HashSet::from(["dry-run".into()]),
            consent: false,
            confirmations,
            platform: None,
            target_app: None,
            capture_mode: "screen".into(),
            capabilities: HashSet::new(),
            display: 0,
            displays: BTreeMap::new(),
            state: serde_json::Map::new(),
            held: Vec::new(),
            frames_held: None,
            status: "Listening".into(),
            serial: 0,
            cmd_id: None,
            current: None,
            tasks: BTreeMap::new(),
            queued: VecDeque::new(),
            paused: false,
            stopping: false,
            memory: String::new(),
            last_scroll: None,
            request_pointer: None,
            audio: Vec::new(),
            audio_overflow: false,
            said_lines: VecDeque::with_capacity(8),
            pending: HashMap::new(),
            rules: Rules::new(platform_of(None)),
            screen: ScreenRest::new(rest_s),
            colleague: None,
        }
    }

    pub fn now(&self) -> f64 {
        self.clock_start.elapsed().as_secs_f64()
    }

    pub fn emit(&mut self, kind: &str, data: Value) {
        if kind == "say"
            && let Some(t) = data.get("text").and_then(Value::as_str)
        {
            if self.said_lines.len() >= 8 {
                self.said_lines.pop_front();
            }
            self.said_lines.push_back((self.now(), t.to_string()));
        }
        let msg = make_event(kind, &self.id, self.now(), data);
        let _ = self.tx.send(OutMsg::Text(msg));
    }

    pub fn set_label(&mut self, value: &str) {
        if value == "Paused" || value == "Listening" {
            self.held.clear();
        }
        if self.status != value {
            self.status = value.to_string();
            self.emit("computer.label.updated", json!({ "label": self.status }));
        }
    }

    pub fn screen_in_use(&self) -> bool {
        self.current.is_some()
    }

    pub fn tick_screen_rest(&mut self) {
        let in_use = self.screen_in_use();
        if let Some((on, fps)) = self.screen.poll_rest(in_use) {
            if !on {
                self.ring.clear();
            }
            let mut data = json!({ "on": on });
            if let Some(f) = fps {
                data["fps"] = json!(f);
            }
            self.emit("screen.need", data);
        }
    }

    pub fn need_screen(&mut self) {
        if let Some((on, fps)) = self.screen.need_screen() {
            let mut data = json!({ "on": on });
            if let Some(f) = fps {
                data["fps"] = json!(f);
            }
            self.emit("screen.need", data);
        }
    }

    pub fn validate_mode(&self, mode: &str) -> Result<(), String> {
        if !MODES.contains(&mode) || !self.modes.contains(mode) {
            return Err("mode unavailable on this client".into());
        }
        if mode == "drive" && !self.consent {
            return Err("drive requires explicit app consent".into());
        }
        Ok(())
    }

    pub fn handle_create(&mut self, data: &serde_json::Map<String, Value>) -> Result<(), String> {
        let modes = data
            .get("modes")
            .and_then(Value::as_array)
            .ok_or_else(|| "invalid session capabilities".to_string())?;
        let displays = data
            .get("displays")
            .and_then(Value::as_array)
            .ok_or_else(|| "invalid session capabilities".to_string())?;
        self.modes = HashSet::from(["dry-run".into()]);
        for m in modes.iter().filter_map(Value::as_str) {
            if MODES.contains(&m) {
                self.modes.insert(m.to_string());
            }
        }
        let asked_drive = data.get("drive_consent").and_then(Value::as_bool) == Some(true);
        self.consent = asked_drive && self.owner;
        let requested_mode = data.get("mode").and_then(Value::as_str).unwrap_or("dry-run");
        self.validate_mode(requested_mode)?;
        self.mode = requested_mode.to_string();
        for d in displays {
            if let Some(id) = d.get("id").and_then(Value::as_u64) {
                if self.displays.is_empty() {
                    self.display = id as u32;
                }
                self.displays.insert(id as u32, d.clone());
            }
        }
        if let Some(caps) = data.get("capabilities").and_then(Value::as_array) {
            self.capabilities = caps.iter().filter_map(Value::as_str).map(String::from).collect();
        }
        self.screen.can_rest = self.capabilities.contains("screen.rest");
        self.target_app = data
            .get("target_app")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty() && s.len() <= 256)
            .map(String::from);
        self.capture_mode = match data.get("capture").and_then(Value::as_str) {
            Some("screen") => "screen".into(),
            Some("app") => "app".into(),
            None if self.target_app.is_some() => "app".into(),
            None => "screen".into(),
            _ => return Err("invalid capture".into()),
        };
        if let Some(asked) = data.get("confirmations").and_then(Value::as_bool) {
            if asked {
                self.confirmations = true;
            } else if self.owner {
                self.confirmations = false;
            }
        }
        if let Some(p) = data.get("platform").and_then(Value::as_str) {
            self.platform = Some(p.to_string());
            self.rules = Rules::new(platform_of(Some(p)));
        }
        self.colleague = data.get("colleague").and_then(Value::as_str).map(String::from);
        let voice_local = colleo_config::egress::stt_is_local(&self.cfg.stt, &self.cfg);
        let mut created = json!({
            "session": self.id,
            "brain": "colleo/0.2-rust",
            "provider": self.cfg.provider,
            "decider": self.cfg.decider,
            "stt": self.cfg.stt,
            "voice_local": voice_local,
            "browser_engine": self.cfg.resolved_browser_engine(detect_ram_gb()),
        });
        if self.capabilities.contains("routines") {
            created["routines"] = json!(true);
        }
        if let Some(proof) = self.owner_proof.clone() {
            created["owner_proof"] = json!(proof);
        }
        self.emit("session.created", created);
        self.emit("computer.label.updated", json!({ "label": self.status }));
        self.need_screen();
        Ok(())
    }

    pub fn handle_binary(&mut self, msg: &[u8]) -> Result<(), String> {
        let (kind, ts, seq, payload) = unpack_media_header(msg).map_err(String::from)?;
        match kind {
            MEDIA_PHONE_VIDEO => Ok(()),
            MEDIA_MIC_PCM => {
                if !payload.len().is_multiple_of(2) {
                    self.audio.clear();
                    return Err("invalid PCM16".into());
                }
                if self.audio_overflow {
                    return Ok(());
                }
                if self.audio.len() + payload.len() > MAX_TALK_BYTES {
                    self.audio.clear();
                    self.audio_overflow = true;
                    return Ok(());
                }
                self.audio.extend_from_slice(payload);
                self.need_screen();
                Ok(())
            }
            MEDIA_FRAME => {
                if self.ring.last_seq() > 0 && seq <= self.ring.last_seq() {
                    return Err("invalid frame sequence".into());
                }
                // Strict idle screen rest: drop frames sent while resting!
                if !self.screen.screen_on {
                    return Ok(());
                }
                let (w, h) = match self.ring.cached_dims(payload) {
                    Some(dims) => dims,
                    None => validate_jpeg(payload)?,
                };
                let mut meta = serde_json::Map::new();
                meta.insert("client_ts".into(), json!(ts));
                meta.insert("display".into(), json!(self.display));
                self.ring.push(MediaFrame {
                    seq,
                    jpeg: payload.to_vec(),
                    width: w,
                    height: h,
                    t: self.now(),
                    changed: true,
                    meta,
                });
                Ok(())
            }
            _ => Err("invalid frame kind".into()),
        }
    }

    pub fn add_task(&mut self, title: &str, user_origin: bool) -> u64 {
        let id = self.ids.next_id();
        let task = SessionTask {
            id,
            title: title.to_string(),
            status: "active".into(),
            stopped: false,
            user_origin,
            notes: Vec::new(),
        };
        let desc = task.describe();
        self.tasks.insert(id, task);
        self.current = Some(id);
        self.emit("task.updated", desc);
        id
    }

    pub fn finish_task(&mut self, id: u64, stopped: bool, note: Option<String>) {
        if let Some(t) = self.tasks.get_mut(&id) {
            t.status = "done".into();
            t.stopped = stopped;
            if let Some(n) = note {
                t.notes.push(n);
            }
            let desc = t.describe();
            self.emit("task.updated", desc);
        }
        if self.current == Some(id) {
            self.current = None;
        }
    }

    /// Execute an instant command with **zero blocking wait** before feedback & dispatch,
    /// then spawn async `AdaptiveSettleDetector` movement verification for scroll/repeat.
    pub fn try_instant(&mut self, text: &str, user_origin: bool, sess_arc: &Arc<Mutex<Session>>) -> Option<Value> {
        let front = self.state.get("frontmost_app").and_then(Value::as_str);
        let app = self.target_app.as_deref().or(front);
        let intent = match_instant(text, self.last_scroll, Some(self.now()), self.platform.as_deref(), app)?;
        let task_id = self.add_task(text, user_origin);
        self.need_screen();

        let (w, h, frame_opt) = match self.ring.newest() {
            Some(f) => (f.width as i64, f.height as i64, Some(f)),
            None => (1280, 720, None),
        };
        let ptr = self.request_pointer.and_then(|(px, py)| {
            frame_opt.as_ref().and_then(|f| {
                let mut disp_map = serde_json::Map::new();
                for (id, v) in &self.displays {
                    disp_map.insert(id.to_string(), v.clone());
                }
                let fmeta = Value::Object(f.meta.clone());
                let dval = Value::Object(disp_map);
                pointer_in_frame(px, py, f.width as i64, f.height as i64, &fmeta, &dval)
            })
        });
        let lines = match plan_instant(&intent, w, h, ptr) {
            Ok(l) => l,
            Err(e) => {
                self.finish_task(task_id, true, Some(e.0.clone()));
                self.emit("error", json!({ "code": "instant", "message": e.0 }));
                return self.tasks.get(&task_id).map(SessionTask::describe);
            }
        };

        let mut parser = LineParser::new(
            Some(w),
            Some(h),
            "pixels",
            None,
            self.platform.as_deref() == Some("windows"),
        )
        .ok()?;
        let mut items = Vec::new();
        let mut first_target: Option<Value> = None;
        let mut first_cmd_id = String::new();
        let frame_seq = frame_opt.as_ref().map(|f| f.seq).unwrap_or(0);
        let before_jpeg = frame_opt.as_ref().map(|f| f.jpeg.clone());

        for line in &lines {
            for parsed in parser.feed(&format!("{line}\n")) {
                let Parsed::Command(cmd) = parsed else { continue };
                if self.mode == "guide" && !GUIDE_VERBS.contains(&cmd.verb.as_str()) {
                    self.finish_task(task_id, true, Some("Guide mode never acts".into()));
                    self.emit("error", json!({ "code": "instant", "message": "Guide mode never acts; switch to Background or Drive to run it" }));
                    return self.tasks.get(&task_id).map(SessionTask::describe);
                }
                let verdict = assess_command(
                    &mut self.rules,
                    &cmd,
                    &self.held,
                    self.confirmations,
                    self.mode != "dry-run",
                );
                if verdict.action == Action::Deny {
                    self.finish_task(task_id, true, Some(verdict.reason.clone()));
                    self.emit("error", json!({ "code": "instant", "message": verdict.reason }));
                    return self.tasks.get(&task_id).map(SessionTask::describe);
                }
                self.serial += 1;
                let cmd_id = format!("c_{:012}", self.serial);
                self.cmd_id = Some(cmd_id.clone());
                let preview = frame_opt.as_ref().and_then(|f| target_of(&cmd, f));
                if first_cmd_id.is_empty() {
                    first_cmd_id = cmd_id.clone();
                    first_target = preview.clone();
                }
                // Step 1: emit immediate feedback/pointer BEFORE sending command (target < 5ms).
                let mut started = json!({ "cmd_id": cmd_id });
                if let Some(ref pt) = preview {
                    started["target"] = pt.clone();
                    started["frame_seq"] = json!(frame_seq);
                }
                self.emit("computer.safety.started", started);
                if cmd.verb == "scroll" {
                    let dx = cmd.args.get("dx").and_then(Value::as_i64).unwrap_or(0);
                    let dy = cmd.args.get("dy").and_then(Value::as_i64).unwrap_or(0);
                    self.last_scroll = Some((self.now(), dx, dy));
                }
                let mut item = json!({
                    "cmd_id": cmd_id,
                    "line": cmd.raw,
                    "seq": frame_seq,
                    "frame_seq": frame_seq,
                    "mode": self.mode,
                });
                if let Some(pt) = preview {
                    item["target"] = pt;
                }
                items.push(item);
            }
        }

        // Step 2: dispatch immediately (no blocking wait on fresh() or screen_moved()).
        let _ = first_target;
        self.set_label("Working");
        if self.mode == "dry-run" || items.is_empty() {
            self.emit(
                "computer.safety.finished",
                json!({ "cmd_id": first_cmd_id, "outcome": "allow", "risk": 0.0, "reason": "instant" }),
            );
            self.finish_task(task_id, false, Some(format!("instant: {}", lines.join("; "))));
            self.set_label("Listening");
        } else {
            self.emit("computer.commands", json!({ "cmds": items }));
            // Step 3: async settle check on scroll/repeat — emits error ONLY if nothing moved!
            if (intent.kind == "scroll" || intent.kind == "repeat")
                && let Some(before) = before_jpeg
            {
                let sess_bg = Arc::clone(sess_arc);
                let title = text.to_string();
                let ring_bg = self.ring.clone();
                let start_seq = frame_seq;
                tokio::spawn(async move {
                    let detector = AdaptiveSettleDetector::fast_scroll_default();
                    let outcome = detector
                        .wait_until_settled(|| {
                            let seq = ring_bg.last_seq();
                            (seq as u64, if seq > start_seq { 1.0 } else { 0.0 })
                        })
                        .await;
                    let moved = match ring_bg.newest() {
                        Some(after) if after.seq > start_seq => frame_moved(&before, &after.jpeg, 0.5),
                        _ => false,
                    };
                    let mut s = sess_bg.lock().await;
                    if !moved {
                        let msg = if outcome.elapsed_ms >= detector.max_wait.as_secs_f64() * 1000.0
                            && ring_bg.last_seq() <= start_seq
                        {
                            format!(
                                "“{}”: scroll sent, but no new screen frame came to check that anything moved.",
                                title.chars().take(80).collect::<String>()
                            )
                        } else {
                            format!(
                                "“{}”: scrolled, but nothing on screen moved. Point at what should scroll and say it again.",
                                title.chars().take(80).collect::<String>()
                            )
                        };
                        s.emit("error", json!({ "code": "instant", "message": msg }));
                    }
                });
            }
        }
        self.tasks.get(&task_id).map(SessionTask::describe)
    }

    pub fn prepare_command_item(&mut self, cmd: &colleo_lines::Command, frame: &MediaFrame) -> Result<Value, String> {
        if let Some(refusal) = type_too_long(cmd, &self.mode, self.platform.as_deref()) {
            return Err(refusal);
        }
        if is_stale(cmd, frame, self.ring.newest().as_ref(), self.now()) {
            return Err("stale_target".into());
        }
        self.serial += 1;
        let cmd_id = format!("c_{:012}", self.serial);
        self.cmd_id = Some(cmd_id.clone());
        let mut item = json!({
            "cmd_id": cmd_id,
            "line": cmd.raw,
            "seq": frame.seq,
            "frame_seq": frame.seq,
            "mode": self.mode,
        });
        if let Some(pt) = target_of(cmd, frame) {
            item["target"] = pt;
        }
        if cmd.verb == "copy" {
            let x = cmd.args.get("x").and_then(Value::as_i64).unwrap_or(0);
            let y = cmd.args.get("y").and_then(Value::as_i64).unwrap_or(0);
            let w = cmd.args.get("w").and_then(Value::as_i64).unwrap_or(0);
            let h = cmd.args.get("h").and_then(Value::as_i64).unwrap_or(0);
            let Some((png, cw, ch)) = crop_png(&frame.jpeg, x, y, w, h) else {
                return Err("bad_command: nothing to copy in that region".into());
            };
            item["image"] = json!({ "png": png, "width": cw, "height": ch });
        }
        if ELEMENT_REF_VERBS.contains(&cmd.verb.as_str()) {
            let table = cmd
                .args
                .get("table")
                .cloned()
                .ok_or_else(|| "no element table".to_string())?;
            let n = cmd.args.get("el").cloned().unwrap_or(json!(0));
            item["element"] = json!({ "table": table, "n": n });
        }
        let mut mut_mark = false;
        if MUTATING_VERBS.contains(&cmd.verb.as_str()) {
            mut_mark = true;
        }
        let _ = mut_mark;
        Ok(item)
    }

    pub async fn run_control_op(sess_arc: &Arc<Mutex<Session>>, req: &Value) -> Result<Value, String> {
        let op = req.get("op").and_then(Value::as_str).unwrap_or("");
        match op {
            "tasks" => {
                let s = sess_arc.lock().await;
                Ok(Value::Array(s.tasks.values().map(SessionTask::describe).collect()))
            }
            "task_status" => {
                let id = req
                    .get("id")
                    .and_then(Value::as_u64)
                    .ok_or_else(|| "missing task id".to_string())?;
                let s = sess_arc.lock().await;
                let t = s
                    .tasks
                    .get(&id)
                    .ok_or_else(|| "unknown task: not started in this app session".to_string())?;
                Ok(t.describe())
            }
            "set_mode" => {
                let mode = req
                    .get("mode")
                    .and_then(Value::as_str)
                    .ok_or_else(|| "missing mode".to_string())?;
                let mut s = sess_arc.lock().await;
                if s.current.is_some() {
                    return Err("busy, stop the active task first".into());
                }
                s.validate_mode(mode)?;
                s.mode = mode.to_string();
                Ok(json!({ "mode": s.mode }))
            }
            "stop" => {
                let mut s = sess_arc.lock().await;
                if let Some(cur) = s.current.take() {
                    s.finish_task(cur, true, Some("stopped".into()));
                }
                s.queued.clear();
                s.paused = false;
                s.set_label("Paused");
                Ok(json!({ "stopped": true }))
            }
            "observe" => {
                let (ring, mut label, mode, tasks) = {
                    let mut s = sess_arc.lock().await;
                    s.need_screen();
                    (
                        s.ring.clone(),
                        s.status.clone(),
                        s.mode.clone(),
                        s.tasks.values().map(SessionTask::describe).collect::<Vec<_>>(),
                    )
                };
                let frame = ring
                    .wait_first(Duration::from_secs(5))
                    .await
                    .ok_or_else(|| "no screen frame".to_string())?;
                let _ = &mut label;
                Ok(json!({
                    "jpeg": STANDARD.encode(&frame.jpeg),
                    "seq": frame.seq,
                    "label": label,
                    "mode": mode,
                    "tasks": tasks,
                }))
            }
            "decide" => {
                let (cfg, ring) = {
                    let mut s = sess_arc.lock().await;
                    s.need_screen();
                    (s.cfg.clone(), s.ring.clone())
                };
                let qs: Vec<colleo_providers::decide::Question> =
                    serde_json::from_value(req.get("questions").cloned().unwrap_or_else(|| json!([])))
                        .map_err(|e| format!("invalid questions: {e}"))?;
                let imgs: Vec<ProviderFrame> = ring
                    .latest(1)
                    .into_iter()
                    .map(|f| ProviderFrame {
                        jpeg: f.jpeg,
                        width: f.width,
                        height: f.height,
                        mime: "image/jpeg".into(),
                        t: f.t,
                        meta: Value::Object(f.meta),
                    })
                    .collect();
                let answers = decide(&cfg.decider, &cfg, &qs, "", &imgs)
                    .await
                    .map_err(|e| e.to_string())?;
                serde_json::to_value(answers).map_err(|e| e.to_string())
            }
            "run_task" => {
                let text = req.get("text").and_then(Value::as_str).unwrap_or("").trim().to_string();
                if text.is_empty() {
                    return Err("empty task".into());
                }
                let mut s = sess_arc.lock().await;
                if let Some(desc) = s.try_instant(&text, false, sess_arc) {
                    return Ok(desc);
                }
                let task_id = s.add_task(&text, false);
                let cfg = s.cfg.clone();
                let ring = s.ring.clone();
                let desc = s.tasks.get(&task_id).map(SessionTask::describe).unwrap_or(json!({}));
                let sess_bg = Arc::clone(sess_arc);
                tokio::spawn(async move {
                    run_planner_task(sess_bg, task_id, text, cfg, ring).await;
                });
                Ok(desc)
            }
            _ => Err("unknown operation".into()),
        }
    }
}

pub async fn run_planner_task(sess_arc: Arc<Mutex<Session>>, task_id: u64, goal: String, cfg: Config, ring: FrameRing) {
    let provider = match colleo_providers::sse::create(&cfg.provider, &cfg) {
        Ok(p) => p,
        Err(e) => {
            let mut s = sess_arc.lock().await;
            s.finish_task(task_id, true, Some(e.to_string()));
            s.emit("error", json!({ "code": "missing_key", "message": e.to_string() }));
            s.set_label("Listening");
            return;
        }
    };
    let rt_cfg = RuntimeConfig::load(
        std::path::Path::new("config/runtime_config.default.json"),
        std::path::Path::new("config/runtime_config.schema.json"),
    )
    .ok();
    let settle = rt_cfg
        .as_ref()
        .map(AdaptiveSettleDetector::from_config)
        .unwrap_or_else(AdaptiveSettleDetector::fast_scroll_default);
    let planner = PlannerLoop::new(&cfg, settle);
    let msgs = vec![
        ProviderMessage {
            role: "system".into(),
            content: "You are Colleo, a computer assistant.".into(),
        },
        ProviderMessage {
            role: "user".into(),
            content: goal,
        },
    ];
    let images: Vec<ProviderFrame> = ring
        .latest(1)
        .into_iter()
        .map(|f| ProviderFrame {
            jpeg: f.jpeg,
            width: f.width,
            height: f.height,
            mime: "image/jpeg".into(),
            t: f.t,
            meta: Value::Object(f.meta),
        })
        .collect();
    let elems = colleo_lines::Elements::default();
    let mut events = Vec::new();
    let ring_seq = ring.clone();
    let res = planner
        .run_turn(
            &provider,
            &msgs,
            &images,
            &elems,
            &mut |ev| events.push(ev),
            &mut || (ring_seq.last_seq() as u64, 0.0),
        )
        .await;
    let mut s = sess_arc.lock().await;
    match res {
        Ok(outcome) => {
            for ev in events {
                if let LineEvent::Feedback(msg) = ev {
                    s.emit("say", json!({ "text": msg }));
                }
            }
            s.finish_task(task_id, false, outcome.done_summary);
        }
        Err(e) => {
            s.finish_task(task_id, true, Some(e.to_string()));
            s.emit("error", json!({ "code": "task", "message": e.to_string() }));
        }
    }
    s.set_label("Listening");
}

pub fn handle_commander_text(sess: &mut Session, text: &str, spoken: bool) -> &'static str {
    let said: Vec<(f64, String)> = sess.said_lines.iter().cloned().collect();
    if spoken && commander::is_echo(text, &said, sess.now()) {
        return "ignore";
    }
    if let Some(route) = commander::by_words(text) {
        return route.kind;
    }
    commander::fallback(text, spoken).kind
}

pub fn detect_ram_gb() -> u64 {
    #[cfg(target_os = "macos")]
    {
        if let Ok(out) = std::process::Command::new("/usr/sbin/sysctl")
            .args(["-n", "hw.memsize"])
            .output()
            && let Ok(bytes) = String::from_utf8_lossy(&out.stdout).trim().parse::<u64>()
        {
            return bytes / (1024 * 1024 * 1024);
        }
    }
    8
}

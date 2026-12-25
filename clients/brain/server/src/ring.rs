//! Frame ring buffer with async wait notifications (`wait_first` / `wait_for`).

use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::Notify;

#[derive(Debug, Clone)]
pub struct MediaFrame {
    pub seq: u32,
    pub jpeg: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub t: f64,
    pub changed: bool,
    pub meta: serde_json::Map<String, serde_json::Value>,
}

#[derive(Clone)]
pub struct FrameRing {
    inner: Arc<Mutex<RingInner>>,
    notify: Arc<Notify>,
}

struct RingInner {
    cap: usize,
    frames: VecDeque<MediaFrame>,
    last_seq: u32,
    validated_jpeg: Option<(Vec<u8>, u32, u32)>,
}

impl FrameRing {
    pub fn new(cap: usize) -> Self {
        Self {
            inner: Arc::new(Mutex::new(RingInner {
                cap: cap.max(1),
                frames: VecDeque::with_capacity(cap.max(1)),
                last_seq: 0,
                validated_jpeg: None,
            })),
            notify: Arc::new(Notify::new()),
        }
    }

    pub fn cached_dims(&self, jpeg: &[u8]) -> Option<(u32, u32)> {
        let g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.validated_jpeg
            .as_ref()
            .filter(|(prev, _, _)| prev.as_slice() == jpeg)
            .map(|(_, w, h)| (*w, *h))
    }

    pub fn last_seq(&self) -> u32 {
        self.inner.lock().unwrap_or_else(|e| e.into_inner()).last_seq
    }

    pub fn push(&self, mut frame: MediaFrame) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let changed = g.frames.back().is_none_or(|p| p.jpeg != frame.jpeg);
        frame.changed = changed;
        g.last_seq = frame.seq;
        g.validated_jpeg = Some((frame.jpeg.clone(), frame.width, frame.height));
        if g.frames.len() >= g.cap {
            g.frames.pop_front();
        }
        g.frames.push_back(frame);
        drop(g);
        self.notify.notify_waiters();
    }

    pub fn newest(&self) -> Option<MediaFrame> {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .frames
            .back()
            .cloned()
    }

    pub fn latest(&self, n: usize) -> Vec<MediaFrame> {
        let g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let skip = g.frames.len().saturating_sub(n);
        g.frames.iter().skip(skip).cloned().collect()
    }

    pub fn update_meta(&self, seq: u32, patch: &serde_json::Map<String, serde_json::Value>) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(f) = g.frames.iter_mut().find(|f| f.seq == seq) {
            for k in ["display", "scale", "changed_rect", "region", "windows"] {
                if let Some(v) = patch.get(k) {
                    f.meta.insert(k.to_string(), v.clone());
                }
            }
            if let Some(cap) = patch.get("captured").and_then(serde_json::Value::as_f64)
                && cap.is_finite()
            {
                let client_ts = f.meta.get("client_ts").and_then(serde_json::Value::as_f64);
                if client_ts.is_none_or(|ts| cap <= ts) {
                    f.meta.insert("captured".into(), serde_json::json!(cap));
                }
            }
            f.meta.insert("meta_received".into(), serde_json::Value::Bool(true));
        }
        drop(g);
        self.notify.notify_waiters();
    }

    pub fn clear(&self) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.frames.clear();
        g.validated_jpeg = None;
        drop(g);
        self.notify.notify_waiters();
    }

    pub fn notify(&self) {
        self.notify.notify_waiters();
    }

    pub async fn wait_first(&self, timeout: Duration) -> Option<MediaFrame> {
        self.wait_for(|_| true, timeout).await
    }

    pub async fn wait_for(&self, mut pred: impl FnMut(&MediaFrame) -> bool, timeout: Duration) -> Option<MediaFrame> {
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            let notified = self.notify.notified();
            if let Some(f) = self.newest()
                && pred(&f)
            {
                return Some(f);
            }
            let now = tokio::time::Instant::now();
            if now >= deadline {
                return None;
            }
            if tokio::time::timeout(deadline - now, notified).await.is_err() {
                return self.newest().filter(|f| pred(f));
            }
        }
    }
}

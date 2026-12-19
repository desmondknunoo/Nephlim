// Nephlim owns capture and input. A separate Rust process proposes actions only.
mod commands;
mod planner;
mod session;
mod voice;
use std::io::{BufRead, BufReader, Cursor, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::Arc;
use std::time::{Duration, Instant};

use base64::Engine as _;
use egui::{Align, Color32, FontId, Layout, RichText, Stroke, TextureHandle};
use serde::{Deserialize, Serialize};

const ALLOWLIST: [&str; 3] = [
    "nvidia/nemotron-3.5-super-vl:free",
    "google/gemma-4-31b-it:free",
    "google/gemma-4-26b-a4b-it:free",
];
const TEAL: Color32 = Color32::from_rgb(0, 115, 107);
const RED: Color32 = Color32::from_rgb(193, 42, 53);
const PAPER: Color32 = Color32::from_rgb(249, 249, 251);
const PAPER_DEEP: Color32 = Color32::from_rgb(234, 235, 240);
const CARD: Color32 = Color32::WHITE;
const INK: Color32 = Color32::from_rgb(28, 29, 33);
const MUTED: Color32 = Color32::from_rgb(99, 101, 111);
const BORDER: Color32 = Color32::from_rgb(221, 222, 228);
const FRAME_TTL_SECS: u64 = 120;

fn icon(ui: &mut egui::Ui, glyph: &str, label: &str, color: Color32) -> bool {
    let r = ui.add(
        egui::Button::new(RichText::new(glyph).size(22.).color(color))
            .min_size(egui::vec2(34., 34.))
            .corner_radius(17)
            .frame_when_inactive(false),
    );
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, label));
    r.on_hover_text(label).clicked()
}
fn parse_inline(s: &str) -> Vec<(String, bool, bool)> {
    let chars: Vec<char> = s.chars().collect();
    let mut out: Vec<(String, bool, bool)> = Vec::new();
    let mut cur = String::new();
    let mut bold = false;
    let mut code = false;
    let mut i = 0;
    while i < chars.len() {
        if !code && chars[i] == '*' && i + 1 < chars.len() && chars[i + 1] == '*' {
            if !cur.is_empty() {
                out.push((std::mem::take(&mut cur), bold, code));
            }
            bold = !bold;
            i += 2;
        } else if !bold && chars[i] == '`' {
            if !cur.is_empty() {
                out.push((std::mem::take(&mut cur), bold, code));
            }
            code = !code;
            i += 1;
        } else {
            cur.push(chars[i]);
            i += 1;
        }
    }
    if !cur.is_empty() {
        out.push((cur, bold, code));
    }
    out
}

/// Minimal markdown for model replies: paragraphs, `- ` bullets, **bold**, `code`.
fn render_markdown(ui: &mut egui::Ui, text: &str) {
    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            ui.add_space(5.0);
            continue;
        }
        let (bullet, content) = match line.strip_prefix("- ").or_else(|| line.strip_prefix("* ")) {
            Some(rest) => (true, rest),
            None => (false, line),
        };
        ui.horizontal_wrapped(|ui| {
            ui.spacing_mut().item_spacing.x = 4.0;
            if bullet {
                ui.label(RichText::new("\u{2022}").color(TEAL).strong());
            }
            for (txt, bold, code) in parse_inline(content) {
                let mut rt = RichText::new(txt).color(INK);
                if bold {
                    rt = rt.strong();
                }
                if code {
                    rt = rt.monospace().background_color(PAPER_DEEP);
                }
                ui.label(rt);
            }
        });
        ui.add_space(2.0);
    }
}

#[derive(Clone, Copy, PartialEq, Serialize, Deserialize, Default)]
enum Speed {
    Deliberate,
    #[default]
    Balanced,
    Fast,
}

fn patch(img: &image::RgbaImage, x: u32, y: u32) -> image::RgbaImage {
    let (w, h) = img.dimensions();
    let left = (((w - 1) as u64 * x as u64 + 500) / 1000) as u32;
    let top = (((h - 1) as u64 * y as u64 + 500) / 1000) as u32;
    let (a, b) = (left.saturating_sub(24), top.saturating_sub(24));
    image::imageops::crop_imm(img, a, b, 49.min(w - a), 49.min(h - b)).to_image()
}
#[test]
fn patch_detects_target_change() {
    let mut img = image::RgbaImage::new(200, 200);
    let original = patch(&img, 1000, 1000);
    img.put_pixel(199, 199, image::Rgba([1, 2, 3, 4]));
    assert_ne!(original, patch(&img, 1000, 1000));
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct Settings {
    #[serde(default)]
    typing: bool,
    #[serde(default)]
    wake: bool,
    #[serde(default)]
    voice: i32,
    #[serde(default)]
    speed: Speed,
    speak_replies: bool,
    include_history: bool,
    floating: bool,
    timeout_secs: u64,
    preferred_model: String,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            typing: false,
            wake: false,
            voice: 0,
            speed: Speed::Balanced,
            speak_replies: true,
            include_history: true,
            floating: true,
            timeout_secs: 60,
            preferred_model: String::new(),
        }
    }
}

fn settings_path() -> PathBuf {
    let home = std::env::home_dir().unwrap_or_default();
    let base = if cfg!(windows) {
        std::env::var_os("APPDATA")
            .map(PathBuf::from)
            .unwrap_or(home)
    } else if cfg!(target_os = "macos") {
        home.join("Library/Application Support")
    } else {
        std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .unwrap_or(home.join(".config"))
    };
    base.join("Nephlim/settings.json")
}

impl Settings {
    fn load() -> Self {
        let path = settings_path();
        if let Ok(text) = std::fs::read_to_string(&path) {
            if let Ok(mut s) = serde_json::from_str::<Settings>(&text) {
                if ![30, 60, 90, 120].contains(&s.timeout_secs) {
                    s.timeout_secs = 60;
                }
                if !s.preferred_model.is_empty() && !ALLOWLIST.contains(&s.preferred_model.as_str())
                {
                    s.preferred_model = String::new();
                }
                return s;
            }
        }
        Self::default()
    }

    fn save(&self) {
        let path = settings_path();
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        if let Ok(text) = serde_json::to_string_pretty(self) {
            let _ = std::fs::write(&path, text);
        }
    }
}

// MARK: - Models

#[derive(Clone, Copy, PartialEq)]
enum Role {
    User,
    Assistant,
    System,
}

impl Role {
    fn history_role(self) -> &'static str {
        match self {
            Role::User => "user",
            Role::Assistant => "assistant",
            Role::System => "system",
        }
    }
}

#[derive(Clone)]
struct ChatMsg {
    role: Role,
    text: String,
    model: Option<String>,
}

struct CaptureCtx {
    id: u64,
    rgba: image::RgbaImage,
    texture: Option<TextureHandle>,
    jpeg_b64: String,
    owner: String,
    display_id: u32,
    bounds_w: u32,
    bounds_h: u32,
    captured_at: Instant,
}

impl CaptureCtx {
    fn age(&self) -> Duration {
        self.captured_at.elapsed()
    }
    fn stale(&self) -> bool {
        self.age().as_secs() >= FRAME_TTL_SECS
    }
    fn expires_in(&self) -> u64 {
        FRAME_TTL_SECS.saturating_sub(self.age().as_secs())
    }
}

#[derive(Clone)]
struct PendingAction {
    id: u64,
    verb: String,
    x: u32,
    y: u32,
    dy: i32,
    risk: String,
    capture_id: u64,
    prompt: String,
    note: String,
}

impl PendingAction {
    fn label(&self) -> String {
        match self.verb.as_str() {
            "scroll" => {
                if self.dy > 0 {
                    "Scroll up".to_string()
                } else {
                    "Scroll down".to_string()
                }
            }
            "click" => "Click".to_string(),
            _ => "Move".to_string(),
        }
    }
}

enum UiMsg {
    Worker {
        gen: u64,
        line: String,
    },
    ActionDone {
        gen: u64,
        result: Result<String, String>,
    },
}

struct WorkerHandle {
    child: Child,
    gen: u64,
    sent_id: u64,
    started: Instant,
    capture_id: Option<u64>,
    prompt: String,
}

// MARK: - Worker discovery / spawn

fn spawn_worker(request_line: &str, gen: u64, tx: Sender<UiMsg>) -> Result<Child, String> {
    let mut cmd = Command::new(std::env::current_exe().map_err(|e| e.to_string())?);
    cmd.arg("--planner");
    cmd.stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    let mut child = cmd.spawn().map_err(|e| format!("launch failed: {e}"))?;
    if let Some(mut stdin) = child.stdin.take() {
        stdin
            .write_all(request_line.as_bytes())
            .and_then(|_| stdin.write_all(b"\n"))
            .map_err(|e| format!("write failed: {e}"))?;
    }
    if let Some(stdout) = child.stdout.take() {
        std::thread::spawn(move || {
            let mut reader = BufReader::new(stdout);
            let mut line = String::new();
            let _ = reader.read_line(&mut line);
            let _ = tx.send(UiMsg::Worker { gen, line });
        });
    }
    Ok(child)
}

// MARK: - Capture

fn capture_now(capture_id: u64) -> Result<CaptureCtx, String> {
    let monitors = xcap::Monitor::all().map_err(|e| format!("monitor list: {e:?}"))?;
    let monitor = monitors
        .into_iter()
        .find(|m| m.is_primary().unwrap_or(false))
        .ok_or_else(|| "no primary monitor found".to_string())?;
    let owner = monitor
        .name()
        .unwrap_or_else(|_| "Main display".to_string());
    let display_id = monitor.id().unwrap_or(0);
    let bounds_w = monitor.width().unwrap_or(0);
    let bounds_h = monitor.height().unwrap_or(0);
    let rgba = monitor
        .capture_image()
        .map_err(|e| format!("capture failed (grant Screen Recording to Nephlim): {e:?}"))?;
    let dyn_img = image::DynamicImage::ImageRgba8(rgba.clone());
    let mut buf: Vec<u8> = Vec::new();
    dyn_img
        .write_to(&mut Cursor::new(&mut buf), image::ImageFormat::Jpeg)
        .map_err(|e| format!("jpeg encode: {e}"))?;
    let jpeg_b64 = base64::engine::general_purpose::STANDARD.encode(&buf);
    Ok(CaptureCtx {
        id: capture_id,
        rgba,
        texture: None,
        jpeg_b64,
        owner,
        display_id,
        bounds_w,
        bounds_h,
        captured_at: Instant::now(),
    })
}

// MARK: - App

struct RustApp {
    session: session::Session,
    messages: Vec<ChatMsg>,
    input: String,
    loading: bool,
    drive: bool,
    performing: bool,
    worker: Option<WorkerHandle>,
    next_req_id: u64,
    generation: u64,
    capture_counter: u64,
    action_counter: u64,
    capture: Option<CaptureCtx>,
    pending: Option<PendingAction>,
    risk_ack: bool,
    status: String,
    last_model: Option<String>,
    settings: Settings,
    tx: Sender<UiMsg>,
    rx: Receiver<UiMsg>,
    dictating: bool,
    say_child: Option<Child>,
    perform_cancel: Arc<AtomicBool>,
    last_escape: Option<Instant>,
    prefs: bool,
    styled: bool,
}

impl RustApp {
    fn new(settings: Settings) -> Self {
        let (tx, rx) = channel::<UiMsg>();
        let app = Self {
            session: session::Session::default(),
            messages: Vec::new(),
            input: String::new(),
            loading: false,
            drive: false,
            performing: false,
            worker: None,
            next_req_id: 1,
            generation: 0,
            capture_counter: 0,
            action_counter: 0,
            capture: None,
            pending: None,
            risk_ack: false,
            status: "Ready".to_string(),
            last_model: None,
            settings,
            tx,
            rx,
            dictating: false,
            say_child: None,
            perform_cancel: Arc::new(AtomicBool::new(false)),
            last_escape: None,
            prefs: false,
            styled: false,
        };
        app
    }

    fn system(&mut self, text: impl Into<String>) {
        self.messages.push(ChatMsg {
            role: Role::System,
            text: text.into(),
            model: None,
        });
    }

    fn history_json(&self) -> String {
        let filtered: Vec<&ChatMsg> = self
            .messages
            .iter()
            .filter(|m| m.role != Role::System)
            .collect();
        let start = filtered.len().saturating_sub(8);
        let prior: Vec<serde_json::Value> = filtered[start..]
            .iter()
            .map(|m| serde_json::json!({"role": m.role.history_role(), "content": m.text}))
            .collect();
        serde_json::Value::Array(prior).to_string()
    }

    fn send(&mut self, include_screenshot: bool) {
        let prompt = self.input.trim().to_string();
        if prompt.is_empty() {
            self.status = if include_screenshot {
                "Type what to ask about the captured screen first.".to_string()
            } else {
                "Type a question first.".to_string()
            };
            return;
        }
        let (frame_b64, capture_id) = if include_screenshot {
            match &self.capture {
                Some(c) if !c.stale() => (Some(c.jpeg_b64.clone()), Some(c.id)),
                _ => {
                    self.system("No fresh preview to send. Capture the screen again first.");
                    return;
                }
            }
        } else {
            (None, None)
        };
        if self.loading || self.performing || (self.say_child.is_some() || voice::speak(-2, None)) {
            self.cancel_work();
        }
        self.pending = None;
        self.drive = false;
        self.risk_ack = false;
        let history = if !include_screenshot && self.settings.include_history {
            Some(self.history_json())
        } else {
            None
        };

        let sent_id = self.next_req_id;
        self.next_req_id += 1;
        let mut params = serde_json::Map::new();
        params.insert("prompt".into(), serde_json::Value::String(prompt.clone()));
        if let Some(f) = frame_b64 {
            params.insert("frame".into(), serde_json::Value::String(f));
        }
        if let Some(h) = history {
            params.insert("history".into(), serde_json::Value::String(h));
        }
        if !self.settings.preferred_model.is_empty()
            && ALLOWLIST.contains(&self.settings.preferred_model.as_str())
        {
            params.insert(
                "model".into(),
                serde_json::Value::String(self.settings.preferred_model.clone()),
            );
        }
        let request = serde_json::json!({
            "jsonrpc": "2.0",
            "id": sent_id,
            "method": "task.start",
            "params": serde_json::Value::Object(params),
        });
        let line = request.to_string();

        self.generation += 1;
        let gen = self.generation;
        self.messages.push(ChatMsg {
            role: Role::User,
            text: prompt.clone(),
            model: None,
        });
        self.input.clear();
        self.loading = true;
        self.status = if include_screenshot {
            "Sending approved screenshot + prompt to the model...".to_string()
        } else {
            "Asking the model...".to_string()
        };

        match spawn_worker(&line, gen, self.tx.clone()) {
            Ok(child) => {
                self.worker = Some(WorkerHandle {
                    child,
                    gen,
                    sent_id,
                    started: Instant::now(),
                    capture_id,
                    prompt,
                });
            }
            Err(e) => {
                self.loading = false;
                self.status = "Ready".to_string();
                self.system(format!("Worker launch failed: {e}"));
            }
        }
    }

    fn handle_worker_line(
        &mut self,
        line: String,
        sent_id: u64,
        capture_id: Option<u64>,
        prompt: String,
    ) {
        self.loading = false;
        self.status = "Ready".to_string();
        let value: serde_json::Value = match serde_json::from_str(line.trim()) {
            Ok(v) => v,
            Err(e) => {
                self.system(format!("Bad worker response: {e}"));
                return;
            }
        };
        if value.get("id").and_then(|v| v.as_u64()) != Some(sent_id) {
            self.system("Worker response ID mismatch. Response discarded.");
            return;
        }
        if let Some(err) = value.get("error") {
            let code = err.get("code").and_then(|v| v.as_i64()).unwrap_or(-1);
            let msg = err
                .get("message")
                .and_then(|v| v.as_str())
                .unwrap_or("unknown error");
            self.system(format!("Model error [{code}]: {msg}"));
            if let Some(text) = value.pointer("/result/text").and_then(|v| v.as_str()) {
                let model = value
                    .pointer("/result/model")
                    .and_then(|v| v.as_str())
                    .map(str::to_string);
                self.messages.push(ChatMsg {
                    role: Role::Assistant,
                    text: text.to_string(),
                    model,
                });
            }
            return;
        }
        let Some(result) = value.get("result").and_then(|v| v.as_object()) else {
            self.system("Empty response from worker.");
            return;
        };
        let text = result
            .get("text")
            .and_then(|v| v.as_str())
            .unwrap_or("(empty reply)")
            .to_string();
        let model = result
            .get("model")
            .and_then(|v| v.as_str())
            .map(str::to_string);
        self.last_model = model.clone();
        self.messages.push(ChatMsg {
            role: Role::Assistant,
            text: text.clone(),
            model,
        });

        let get_str_num =
            |obj: &serde_json::Map<String, serde_json::Value>, key: &str| -> Option<i64> {
                obj.get(key)
                    .and_then(|v| v.as_str())
                    .and_then(|s| s.parse::<i64>().ok())
            };
        if let Some(verb) = result
            .get("action")
            .and_then(|v| v.as_str())
            .map(str::to_string)
        {
            let parsed = (|| -> Option<(u32, u32, i32, String)> {
                let x = get_str_num(result, "x")?;
                let y = get_str_num(result, "y")?;
                let dy = get_str_num(result, "dy").unwrap_or(0);
                if !["move", "click", "scroll"].contains(&verb.as_str())
                    || !(0..=1000).contains(&x)
                    || !(0..=1000).contains(&y)
                    || !(-6..=6).contains(&dy)
                {
                    return None;
                }
                let risk = result
                    .get("risk")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                Some((x as u32, y as u32, dy as i32, risk))
            })();
            match (parsed, capture_id) {
                (Some((x, y, dy, risk)), Some(cid))
                    if self.capture.as_ref().map(|c| c.id) == Some(cid) =>
                {
                    self.action_counter += 1;
                    let note = if risk.is_empty() {
                        "Rust v1 local check: frame age, bounds and target pixels (no Accessibility lookup like the Swift build). Test in a disposable window.".to_string()
                    } else {
                        format!("Risk flag \"{risk}\" from the worker rules. Rust v1 also checks frame age, bounds and target pixels. Test in a disposable window.")
                    };
                    let pending = PendingAction {
                        id: self.action_counter,
                        verb: verb.clone(),
                        x,
                        y,
                        dy,
                        risk,
                        capture_id: cid,
                        prompt: prompt.clone(),
                        note,
                    };
                    self.risk_ack = false;
                    self.drive = false;
                    self.pending = Some(pending);
                }
                _ => {
                    self.system("Model proposed an action, but local validation rejected it (or it had no screenshot context). No action taken.");
                }
            }
        }
        if self.settings.speak_replies {
            if self.pending.is_some() {
                self.speak(&format!(
                    "{text} Review the marked target before confirming."
                ));
            } else {
                self.speak(&text);
            }
        }
    }

    fn capture_screen(&mut self) {
        if self.loading || self.performing {
            return;
        }
        self.capture = None;
        self.pending = None;
        self.capture_counter += 1;
        let cid = self.capture_counter;
        match capture_now(cid) {
            Ok(ctx) => {
                self.capture = Some(ctx);
                self.system("Local preview");
                self.pending = None;
                self.risk_ack = false;
                self.status = "Preview captured - not sent yet".to_string();
            }
            Err(e) => {
                self.system(format!("Capture failed: {e}"));
                self.status = "Ready".to_string();
            }
        }
    }

    fn discard_capture(&mut self) {
        self.capture = None;
        self.pending = None;
        self.status = "Preview discarded".to_string();
    }

    fn approve(&mut self) {
        if self.performing {
            return;
        }
        let Some(pending) = self.pending.clone() else {
            return;
        };
        let Some(cap) = &self.capture else {
            self.system("Approval is no longer bound to a frame. Capture again.");
            self.pending = None;
            return;
        };
        if cap.id != pending.capture_id {
            self.system("Approval is no longer bound to this frame. Capture again.");
            self.pending = None;
            return;
        }
        if cap.stale() {
            self.system("This proposal expired with its frame. Capture again.");
            self.pending = None;
            self.capture = None;
            return;
        }
        if !pending.risk.is_empty() && !self.risk_ack {
            self.system("Not performed - tick 'I reviewed this risky action' first.");
            return;
        }
        if !self.drive {
            self.status = format!("Dry run • {} • no input sent", pending.label());
            self.pending = None;
            return;
        }
        self.drive = false;
        let bounds_w = cap.bounds_w.max(1) as f64;
        let bounds_h = cap.bounds_h.max(1) as f64;
        let px = ((pending.x as f64 / 1000.0) * (bounds_w - 1.0)).round() as i32;
        let py = ((pending.y as f64 / 1000.0) * (bounds_h - 1.0)).round() as i32;
        let verb = pending.verb.clone();
        let dy = pending.dy;
        let label = pending.label();
        let x = pending.x;
        let y = pending.y;
        let expected = patch(&cap.rgba, x, y);
        let dimensions = cap.rgba.dimensions();
        let captured = cap.captured_at;
        let display = cap.display_id;
        let delay = match self.settings.speed {
            Speed::Deliberate => 1000,
            Speed::Balanced => 450,
            Speed::Fast => 150,
        };

        if self.session.standby || self.dictating {
            self.stop_mic();
        }
        self.generation += 1;
        let gen = self.generation;
        let cancel = Arc::new(AtomicBool::new(false));
        self.perform_cancel = cancel.clone();
        self.performing = true;
        self.status = "Performing approved action...".to_string();
        let tx = self.tx.clone();
        std::thread::spawn(move || {
            let cancelled = || cancel.load(Ordering::Relaxed);
            let work = (|| -> Result<String, String> {
                std::thread::sleep(Duration::from_millis(delay));
                if cancelled() {
                    return Err("cancelled before input".to_string());
                }
                let monitor = xcap::Monitor::all()
                    .map_err(|_| "Display unavailable")?
                    .into_iter()
                    .find(|m| {
                        m.id().ok() == Some(display)
                            && m.is_primary().unwrap_or(false)
                            && m.x().ok() == Some(0)
                            && m.y().ok() == Some(0)
                            && m.width().ok() == Some(bounds_w as u32)
                            && m.height().ok() == Some(bounds_h as u32)
                    })
                    .ok_or("Display changed. Capture again.")?;
                let fresh = monitor
                    .capture_image()
                    .map_err(|_| "Cannot verify target.")?;
                if fresh.dimensions() != dimensions
                    || patch(&fresh, x, y) != expected
                    || captured.elapsed().as_secs() >= FRAME_TTL_SECS
                {
                    return Err("Target changed or expired. Capture again.".into());
                }
                use enigo::{Axis, Button, Coordinate, Direction, Mouse};
                let mut enigo = enigo::Enigo::new(&enigo::Settings::default()).map_err(|e| {
                    format!("input init failed (grant Accessibility to Nephlim): {e:?}")
                })?;
                if cancelled() {
                    return Err("Cancelled".into());
                }
                enigo
                    .move_mouse(px, py, Coordinate::Abs)
                    .map_err(|e| format!("move failed: {e:?}"))?;
                if cancelled() {
                    return Err("cancelled before input".to_string());
                }
                match verb.as_str() {
                    "click" => enigo
                        .button(Button::Left, Direction::Click)
                        .map_err(|e| format!("click failed: {e:?}"))?,
                    "scroll" => enigo
                        .scroll(-dy, Axis::Vertical)
                        .map_err(|e| format!("scroll failed: {e:?}"))?,
                    _ => {}
                }
                Ok(format!("Performed {label} at ({x}, {y}). Enigo dispatched after your approval; target pixels rechecked."))
            })();
            let _ = tx.send(UiMsg::ActionDone { gen, result: work });
        });
    }

    fn reject(&mut self) {
        if self.pending.take().is_some() {
            self.system("Proposed action rejected. No input was sent.");
            self.status = "Action rejected".to_string();
        }
    }

    fn cancel_work(&mut self) {
        self.stop_mic();
        self.clear_review();
        let was_active =
            self.loading || self.performing || (self.say_child.is_some() || voice::speak(-2, None));
        self.generation += 1;
        if let Some(mut w) = self.worker.take() {
            let _ = w.child.kill();
            let _ = w.child.wait();
        }
        self.perform_cancel.store(true, Ordering::Relaxed);
        self.pending = None;
        self.drive = false;
        self.stop_speaking();
        self.loading = false;
        self.performing = false;
        self.status = "Cancelled".to_string();
        if was_active {
            self.system("Stopped");
        }
    }

    fn emergency_stop(&mut self) {
        self.session.conversation = false;
        if self.settings.wake {
            self.settings.wake = false;
            self.settings.save();
        }
        self.cancel_work();
        self.pending = None;
        self.capture = None;
        self.last_escape = None;
        self.status = "Emergency stop".to_string();
        self.system("Stopped");
    }

    fn handle_escape(&mut self) {
        let now = Instant::now();
        if let Some(last) = self.last_escape {
            if now.duration_since(last) < Duration::from_millis(700) {
                self.emergency_stop();
                return;
            }
        }
        self.last_escape = Some(now);
        self.cancel_work();
    }

    fn speak(&mut self, text: &str) {
        let trimmed = text.trim();
        self.session.playback = trimmed.to_owned();
        if trimmed.is_empty() {
            return;
        }
        if self.session.standby || self.dictating {
            self.stop_mic();
        }
        self.stop_speaking();
        if voice::AVAILABLE {
            let plain = trimmed.replace("**", "").replace(['#', '`'], "");
            voice::speak(self.settings.voice, Some(&plain));
            return;
        }
        let mut cmd = if cfg!(windows) {
            let mut c = Command::new("powershell.exe");
            c.args(["-NoProfile","-NonInteractive","-Command","Add-Type -AssemblyName System.Speech; (New-Object System.Speech.Synthesis.SpeechSynthesizer).Speak([Console]::In.ReadToEnd())"]);
            c
        } else if cfg!(target_os = "macos") {
            Command::new("/usr/bin/say")
        } else {
            let mut c = Command::new("espeak-ng");
            c.arg("--stdin");
            c
        };
        match cmd.stdin(Stdio::piped()).spawn() {
            Ok(mut child) => {
                let mut input = child.stdin.take().unwrap();
                let text = trimmed.to_owned();
                std::thread::spawn(move || {
                    let _ = input.write_all(text.as_bytes());
                });
                self.say_child = Some(child);
            }
            Err(_) => self.system("System speech unavailable. On Linux install espeak-ng."),
        }
    }

    fn stop_speaking(&mut self) {
        if voice::AVAILABLE {
            voice::speak(-1, None);
        }
        if let Some(mut child) = self.say_child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }

    fn poll(&mut self) {
        while let Ok(msg) = self.rx.try_recv() {
            match msg {
                UiMsg::Worker { gen, line } => {
                    let current = self
                        .worker
                        .as_ref()
                        .filter(|w| w.gen == gen)
                        .map(|w| (w.sent_id, w.capture_id, w.prompt.clone()));
                    let Some((sent_id, capture_id, prompt)) = current else {
                        continue;
                    };
                    if let Some(mut w) = self.worker.take() {
                        let _ = w.child.wait();
                    }
                    if line.trim().is_empty() {
                        self.loading = false;
                        self.status = "Ready".to_string();
                        self.system("Worker returned no output (killed, crashed, or busy). Nothing was resent automatically.");
                    } else {
                        self.handle_worker_line(line, sent_id, capture_id, prompt);
                    }
                }
                UiMsg::ActionDone { gen, result } => {
                    if gen != self.generation {
                        continue;
                    }
                    self.performing = false;
                    self.pending = None;
                    match result {
                        Ok(msg) => {
                            self.system(msg);
                            self.status = "Ready".to_string();
                        }
                        Err(e) => {
                            self.system(format!("Action not performed: {e}"));
                            self.status = "Ready".to_string();
                        }
                    }
                }
            }
        }
        // Timeout: kill the worker process so its reader thread unblocks (gen bump discards it).
        let timed_out = self
            .worker
            .as_ref()
            .map(|w| w.started.elapsed().as_secs() >= self.settings.timeout_secs)
            .unwrap_or(false);
        if timed_out {
            if let Some(mut w) = self.worker.take() {
                let _ = w.child.kill();
                let _ = w.child.wait();
            }
            self.generation += 1;
            self.loading = false;
            self.status = "Ready".to_string();
            self.system(format!(
                "Worker timed out after {}s. Nothing was resent automatically.",
                self.settings.timeout_secs
            ));
        }
        if let Some(child) = &mut self.say_child {
            match child.try_wait() {
                Ok(Some(_)) => self.say_child = None,
                Ok(None) => {}
                Err(_) => self.say_child = None,
            }
        }
    }

    fn ensure_texture(&mut self, ctx: &egui::Context) {
        let needs = matches!(&self.capture, Some(c) if c.texture.is_none());
        if !needs {
            return;
        }
        if let Some(cap) = &mut self.capture {
            let (w, h) = cap.rgba.dimensions();
            let img = egui::ColorImage::from_rgba_unmultiplied(
                [w as usize, h as usize],
                cap.rgba.as_raw(),
            );
            cap.texture = Some(ctx.load_texture(
                format!("capture-{}", cap.id),
                img,
                egui::TextureOptions::LINEAR,
            ));
        }
    }

    // MARK: UI pieces

    fn apply_theme(&mut self, ctx: &egui::Context) {
        if self.styled {
            return;
        }
        self.styled = true;
        let mut fonts = egui::FontDefinitions::default();
        fonts.font_data.insert(
            "Phosphor".into(),
            Arc::new(egui::FontData::from_static(include_bytes!(
                "../Phosphor.ttf"
            ))),
        );
        fonts
            .families
            .entry(egui::FontFamily::Proportional)
            .or_default()
            .push("Phosphor".into());
        ctx.set_fonts(fonts);
        let mut visuals = egui::Visuals::light();
        visuals.panel_fill = PAPER;
        visuals.window_fill = CARD;
        visuals.faint_bg_color = PAPER_DEEP;
        visuals.extreme_bg_color = Color32::WHITE;
        visuals.text_edit_bg_color = Some(Color32::WHITE);
        visuals.selection.bg_fill = Color32::from_rgb(208, 238, 234);
        visuals.selection.stroke = Stroke::new(1.0, TEAL);
        visuals.hyperlink_color = TEAL;
        visuals.widgets.noninteractive.corner_radius = egui::CornerRadius::same(8);
        visuals.widgets.inactive.corner_radius = egui::CornerRadius::same(8);
        visuals.widgets.hovered.corner_radius = egui::CornerRadius::same(8);
        visuals.widgets.active.corner_radius = egui::CornerRadius::same(8);
        visuals.widgets.inactive.bg_fill = Color32::WHITE;
        visuals.widgets.inactive.bg_stroke = Stroke::new(1.0, Color32::from_rgb(176, 164, 146));
        visuals.widgets.noninteractive.bg_stroke = Stroke::new(1.0, BORDER);
        visuals.widgets.hovered.bg_stroke = Stroke::new(1.0, TEAL);
        ctx.set_visuals(visuals);

        ctx.global_style_mut(|style| {
            style.spacing.item_spacing = egui::vec2(8.0, 8.0);
            style.spacing.button_padding = egui::vec2(12.0, 7.0);
            style.spacing.menu_width = 280.0;
            style
                .text_styles
                .insert(egui::TextStyle::Body, FontId::proportional(15.0));
            style
                .text_styles
                .insert(egui::TextStyle::Button, FontId::proportional(14.0));
            style
                .text_styles
                .insert(egui::TextStyle::Heading, FontId::proportional(22.0));
            style
                .text_styles
                .insert(egui::TextStyle::Small, FontId::proportional(12.5));
            style
                .text_styles
                .insert(egui::TextStyle::Monospace, FontId::monospace(13.0));
        });
    }

    fn header(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            if icon(ui, "\u{e036}", "Clear task", INK) {
                self.cancel_work();
                self.discard_capture();
                self.messages.clear();
                self.session = session::Session::default();
                self.input.clear();
                self.prefs = false;
            }
            if voice::AVAILABLE {
                let color = if self.settings.wake { TEAL } else { MUTED };
                if icon(ui, "\u{e70c}", "Listen locally for Hey Nephlim", color) {
                    if self.settings.wake {
                        self.settings.wake = false;
                        self.end_conversation();
                    } else {
                        self.prefs = true;
                    }
                }
            }
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if icon(
                    ui,
                    if self.prefs { "\u{e4f6}" } else { "\u{e434}" },
                    "Settings",
                    INK,
                ) {
                    if self.dictating || self.session.standby {
                        self.stop_mic();
                    }
                    self.prefs = !self.prefs;
                }
                if icon(
                    ui,
                    "\u{e3e2}",
                    "Always on top",
                    if self.settings.floating { TEAL } else { MUTED },
                ) {
                    self.settings.floating = !self.settings.floating;
                }
                if icon(
                    ui,
                    if self.settings.speak_replies {
                        "\u{e44a}"
                    } else {
                        "\u{e45a}"
                    },
                    "Speak replies",
                    INK,
                ) {
                    self.settings.speak_replies = !self.settings.speak_replies;
                    if !self.settings.speak_replies {
                        self.stop_speaking();
                    }
                }
            });
        });
    }
    fn workspace(&mut self, ui: &mut egui::Ui) {
        if self.messages.is_empty() && self.capture.is_none() && !self.dictating {
            ui.add_space((ui.available_height() * 0.5 - 24.).max(0.));
            ui.vertical_centered(|ui| {
                ui.label(
                    RichText::new(if self.session.ended {
                        "Conversation ended"
                    } else if voice::AVAILABLE {
                        "What can I do?"
                    } else {
                        "Nephlim"
                    })
                    .size(24.)
                    .color(INK),
                );
                if voice::AVAILABLE && !self.session.ended {
                    ui.label(RichText::new("Try “Open Safari”").color(MUTED));
                }
            });
            return;
        }
        egui::ScrollArea::vertical()
            .auto_shrink([false, false])
            .show(ui, |ui| {
                ui.set_width(ui.available_width());
                self.feedback(ui);
                if self.hearing_words() {
                    return;
                }
                if let Some(c) = self.capture.as_ref() {
                    let (stale, left, owner) = (c.stale(), c.expires_in(), c.owner.clone());
                    ui.ctx().request_repaint_after(Duration::from_secs(1));
                    let marker = self
                        .pending
                        .as_ref()
                        .map(|p| (p.x as f32 / 1000., p.y as f32 / 1000., p.label()));
                    self.draw_preview(ui, marker);
                    ui.horizontal(|ui| {
                        ui.label(if stale {
                            "Expired".into()
                        } else {
                            format!("Snapshot · {left}s")
                        })
                        .on_hover_text(owner);
                        if icon(ui, "\u{e036}", "Retake", INK) {
                            self.clear_review();
                            self.capture_screen();
                        }
                        if icon(ui, "\u{e4f6}", "Discard", INK) {
                            self.clear_review();
                            self.discard_capture();
                        }
                    });
                    if let Some(p) = self.pending.clone() {
                        ui.label(
                            RichText::new(format!("{} · {}, {}", p.label(), p.x, p.y)).strong(),
                        )
                        .on_hover_text(format!(
                            "#{} • {}
{}",
                            p.id, p.prompt, p.note
                        ));
                        if !p.risk.is_empty() {
                            ui.checkbox(&mut self.risk_ack, format!("Review risk · {}", p.risk));
                        }
                        ui.horizontal_wrapped(|ui| {
                            ui.checkbox(&mut self.drive, "Drive once");
                            if ui
                                .add_enabled(
                                    !stale
                                        && !self.performing
                                        && (p.risk.is_empty() || self.risk_ack),
                                    egui::Button::new(if self.drive {
                                        "Approve & perform"
                                    } else {
                                        "Dry run"
                                    }),
                                )
                                .clicked()
                            {
                                self.approve();
                            }
                            if ui.button("Reject").clicked() {
                                self.reject();
                            }
                        });
                    }
                }
                if self.status.starts_with("Dry run") {
                    ui.label(&self.status);
                }
            });
    }
    fn draw_preview(&self, ui: &mut egui::Ui, marker: Option<(f32, f32, String)>) {
        let Some(cap) = &self.capture else { return };
        let Some(tex) = &cap.texture else {
            ui.label("Preparing preview...");
            return;
        };
        let width = ui.available_width();
        let (rect, _resp) = ui.allocate_exact_size(egui::vec2(width, 200.0), egui::Sense::hover());
        let painter = ui.painter();
        painter.rect_filled(rect, egui::CornerRadius::same(8), Color32::from_gray(24));
        painter.rect_stroke(
            rect,
            egui::CornerRadius::same(8),
            Stroke::new(1.0, BORDER),
            egui::StrokeKind::Inside,
        );
        let (iw, ih) = {
            let (w, h) = cap.rgba.dimensions();
            (w.max(1) as f32, h.max(1) as f32)
        };
        let scale = (rect.width() / iw).min(rect.height() / ih);
        let fitted =
            egui::Rect::from_center_size(rect.center(), egui::vec2(iw * scale, ih * scale));
        painter.image(
            tex.id(),
            fitted,
            egui::Rect::from_min_max(egui::Pos2::ZERO, egui::Pos2::new(1.0, 1.0)),
            Color32::WHITE,
        );
        if let Some((nx, ny, label)) = marker {
            let center = egui::Pos2::new(
                fitted.min.x + nx * fitted.width(),
                fitted.min.y + ny * fitted.height(),
            );
            let stroke = Stroke::new(2.5, Color32::from_rgb(220, 38, 38));
            painter.circle_stroke(center, 15.0, stroke);
            painter.line_segment(
                [
                    center - egui::vec2(22.0, 0.0),
                    center + egui::vec2(22.0, 0.0),
                ],
                stroke,
            );
            painter.line_segment(
                [
                    center - egui::vec2(0.0, 22.0),
                    center + egui::vec2(0.0, 22.0),
                ],
                stroke,
            );
            let mut pos = center + egui::vec2(12.0, -24.0);
            if pos.y < rect.min.y + 10.0 {
                pos.y = center.y + 24.0;
            }
            for (off, col) in [
                (egui::vec2(1.0, 1.0), Color32::BLACK),
                (egui::Vec2::ZERO, Color32::WHITE),
            ] {
                painter.text(
                    pos + off,
                    egui::Align2::LEFT_CENTER,
                    &label,
                    FontId::proportional(12.0),
                    col,
                );
            }
        }
    }

    fn preferences(&mut self, ui: &mut egui::Ui) {
        ui.heading("Settings");
        if voice::AVAILABLE {
            ui.checkbox(&mut self.settings.wake, "Listen for “Hey Nephlim”");
            ui.label(
                RichText::new("Speak again after each reply. Say “bye bye” to end. Questions go to OpenRouter as text.")
                    .small()
                    .color(MUTED),
            );
        }
        ui.collapsing("Accessibility", |ui| {
            ui.checkbox(&mut self.settings.typing, "Type commands");
        });
        ui.add_space(16.);
        ui.checkbox(
            &mut self.settings.speak_replies,
            "Speak replies automatically",
        );
        ui.checkbox(
            &mut self.settings.include_history,
            "Remember recent questions",
        );
        if voice::AVAILABLE {
            ui.horizontal_wrapped(|ui| {
                let voices = [
                    "Samantha",
                    "American · Voice 4",
                    "British · Voice 3",
                    "Reed",
                    "Daniel",
                    "Karen",
                ];
                egui::ComboBox::from_id_salt("reply_voice")
                    .selected_text(
                        *voices
                            .get(self.settings.voice as usize)
                            .unwrap_or(&voices[0]),
                    )
                    .show_ui(ui, |ui| {
                        for (id, name) in voices.iter().enumerate() {
                            ui.selectable_value(&mut self.settings.voice, id as i32, *name);
                        }
                    });
                if ui.button("Preview").clicked() {
                    self.speak("Hello, I'm Nephlim. What would you like to work on today?");
                }
            });
        }
        ui.label("Action speed");
        ui.horizontal(|ui| {
            for (speed, name) in [
                (Speed::Deliberate, "Deliberate"),
                (Speed::Balanced, "Balanced"),
                (Speed::Fast, "Fast"),
            ] {
                ui.selectable_value(&mut self.settings.speed, speed, name);
            }
        });
        ui.checkbox(&mut self.settings.floating, "Keep on top");
        egui::ComboBox::from_label("Timeout")
            .selected_text(format!("{} seconds", self.settings.timeout_secs))
            .show_ui(ui, |ui| {
                for t in [30u64, 60, 90, 120] {
                    ui.selectable_value(&mut self.settings.timeout_secs, t, format!("{t} seconds"));
                }
            });
        egui::ComboBox::from_label("Preferred model")
            .selected_text(if self.settings.preferred_model.is_empty() {
                "Automatic".to_string()
            } else {
                self.settings.preferred_model.clone()
            })
            .show_ui(ui, |ui| {
                ui.selectable_value(
                    &mut self.settings.preferred_model,
                    String::new(),
                    "Automatic",
                );
                for m in ALLOWLIST {
                    ui.selectable_value(&mut self.settings.preferred_model, m.to_string(), m);
                }
            });
    }
}

impl Drop for RustApp {
    fn drop(&mut self) {
        self.cancel_work();
    }
}
impl eframe::App for RustApp {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        self.apply_theme(ui.ctx());
        self.poll();
        self.listen(ui.ctx());
        if voice::speak(-2, None) {
            ui.ctx().request_repaint_after(Duration::from_millis(150));
        }
        self.ensure_texture(ui.ctx());
        if self.loading || self.performing {
            ui.ctx().request_repaint_after(Duration::from_millis(70));
        }
        if ui.input(|i| i.modifiers.command && i.key_pressed(egui::Key::Period)) {
            self.cancel_work();
        }
        if ui.input(|i| i.key_pressed(egui::Key::Escape)) {
            self.handle_escape();
        }
        let settings_before = self.settings.clone();
        egui::Panel::top("header")
            .frame(egui::Frame::new().fill(PAPER).inner_margin(10))
            .show(ui, |ui| self.header(ui));
        if !self.prefs {
            egui::Panel::bottom("composer")
                .frame(egui::Frame::new().fill(PAPER).inner_margin(14))
                .show(ui, |ui| self.controls(ui));
        }
        egui::CentralPanel::default()
            .frame(egui::Frame::new().fill(PAPER).inner_margin(20))
            .show(ui, |ui| {
                if self.prefs {
                    egui::ScrollArea::vertical().show(ui, |ui| self.preferences(ui));
                } else {
                    self.workspace(ui);
                }
            });
        if self.settings != settings_before {
            self.settings.save();
            if self.settings.floating != settings_before.floating {
                let level = if self.settings.floating {
                    egui::WindowLevel::AlwaysOnTop
                } else {
                    egui::WindowLevel::Normal
                };
                ui.ctx()
                    .send_viewport_cmd(egui::ViewportCommand::WindowLevel(level));
            }
        }
    }
}

fn run_worker_smoke_test() -> i32 {
    let (tx, rx) = channel::<UiMsg>();
    let req = serde_json::json!({
        "jsonrpc": "2.0",
        "id": 1,
        "method": "task.start",
        "params": {"prompt": "Reply only OK"},
    })
    .to_string();
    let mut child = match spawn_worker(&req, 1, tx) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("SMOKE_FAIL spawn: {e}");
            return 3;
        }
    };
    match rx.recv_timeout(Duration::from_secs(120)) {
        Ok(UiMsg::Worker { line, .. }) => {
            let ok = serde_json::from_str::<serde_json::Value>(&line).is_ok_and(|v| {
                v["id"] == 1
                    && v["result"]["model"]
                        .as_str()
                        .is_some_and(|m| ALLOWLIST.contains(&m))
                    && v["result"]["text"].as_str().map(str::trim) == Some("OK")
            });
            let _ = child.wait();
            if ok {
                println!("SMOKE_OK");
                0
            } else {
                eprintln!("SMOKE_FAIL {line}");
                1
            }
        }
        Ok(UiMsg::ActionDone { .. }) => {
            eprintln!("SMOKE_FAIL unexpected message");
            4
        }
        Err(e) => {
            eprintln!("SMOKE_FAIL recv: {e}");
            let _ = child.kill();
            5
        }
    }
}

fn main() -> eframe::Result {
    if std::env::args().nth(1).as_deref() == Some("--planner") {
        planner::serve();
        return Ok(());
    }
    if std::env::args().any(|a| a == "--worker-smoke-test") {
        std::process::exit(run_worker_smoke_test());
    }
    let settings = Settings::load();
    let level = if settings.floating {
        egui::WindowLevel::AlwaysOnTop
    } else {
        egui::WindowLevel::Normal
    };
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("Nephlim")
            .with_inner_size([424., 364.])
            .with_min_inner_size([365., 300.])
            .with_window_level(level),
        ..Default::default()
    };
    eframe::run_native(
        "Nephlim",
        options,
        Box::new(|_cc| Ok(Box::new(RustApp::new(settings)))),
    )
}

#[test]
fn defaults_to_voice_without_hot_mic() {
    let settings = Settings::default();
    assert!(!settings.typing && !settings.wake && settings.speak_replies);
}
#[test]
fn stale_reply_is_discarded() {
    let mut app = RustApp::new(Settings::default());
    app.loading = true;
    let gen = app.generation;
    app.cancel_work();
    let count = app.messages.len();
    app.tx
        .send(UiMsg::Worker {
            gen,
            line: "late".into(),
        })
        .unwrap();
    app.poll();
    assert_eq!(count, app.messages.len());
    assert!(!app.loading && app.pending.is_none());
}

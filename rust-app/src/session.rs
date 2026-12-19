use super::*;
use commands::{intent, wake_suffix, Intent};

#[derive(Default)]
pub(super) struct Session {
    pub(super) standby: bool,
    exit_only: bool,
    finishing_exit: Option<Instant>,
    pub(super) playback: String,
    pub(super) ended: bool,
    awakened: bool,
    turn: commands::WakeTurn,
    pub(super) conversation: bool,
    last_command: String,
    recording: bool,
    heard: String,
    changed: Option<Instant>,
    retry: Option<Instant>,
    local: Option<(String, String, Instant)>,
    screen_task: String,
    shortcut: bool,
    fault_count: u8,
    started: Option<Instant>,
}
impl RustApp {
    fn answer(&mut self, text: impl Into<String>) {
        let line = text.into();
        if self.settings.speak_replies {
            self.speak(&line);
        }
        self.system(line);
    }
    pub(super) fn stop_mic(&mut self) {
        if self.dictating || self.session.standby || self.session.exit_only {
            voice::record(3);
        }
        self.session.exit_only = false;
        self.session.finishing_exit = None;
        self.session.standby = false;
        self.dictating = false;
        self.session.awakened = false;
        self.session.turn = commands::WakeTurn::default();
        self.session.recording = false;
        self.session.heard.clear();
        self.session.changed = None;
        self.session.retry = Some(Instant::now() + Duration::from_millis(500));
    }
    fn start_mic(&mut self, waiting: bool) {
        self.stop_mic();
        if !waiting {
            self.session.ended = false;
            self.session.conversation = true;
            self.stop_speaking();
            if self.loading || self.performing {
                self.cancel_work();
            }
            self.prefs = false;
        }
        self.session.started = Some(Instant::now());
        self.session.standby = waiting;

        self.dictating = !waiting;
        voice::record(if waiting { 4 } else { 1 });
    }
    fn toggle_talk(&mut self) {
        if self.dictating {
            voice::record(2);
        } else {
            self.start_mic(false);
        }
    }
    pub(super) fn listen(&mut self, ctx: &egui::Context) {
        if !voice::AVAILABLE {
            return;
        }
        ctx.request_repaint_after(Duration::from_millis(if self.dictating { 60 } else { 150 }));
        let event = voice::hotkey();
        self.session.shortcut = event >= 0;
        if event == 1 {
            ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
            ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
            self.toggle_talk();
        }
        let speaking = voice::speak(-2, None);
        self.resume_listening(speaking);
        if !self.session.standby && !self.dictating && !self.session.exit_only {
            return;
        }
        let (state, text) = voice::record(0);
        self.recognition(ctx, &state, text);
    }
    fn resume_listening(&mut self, speaking: bool) {
        if self.prefs {
            if self.session.exit_only || self.dictating || self.session.standby {
                self.stop_mic();
            }
            return;
        }
        if self.session.conversation && (speaking || self.loading || self.performing) {
            if !self.session.exit_only {
                self.stop_mic();
                self.session.exit_only = true;
                voice::record(4);
            }
            return;
        }
        if self.session.exit_only {
            let (state, text) = voice::record(0);
            // Flush the final recognition result before switching back to commands.
            if voice::AVAILABLE && state == "recording" && self.session.finishing_exit.is_none() {
                self.session.finishing_exit = Some(Instant::now());
                voice::record(2);
                return;
            }
            if state == "finishing"
                && self
                    .session
                    .finishing_exit
                    .is_some_and(|t| t.elapsed() < Duration::from_millis(550))
            {
                return;
            }
            let goodbye = commands::exit_during_reply(&text, &self.session.playback);
            self.stop_mic();
            self.session.playback.clear();
            if goodbye {
                self.end_conversation();
                return;
            }
            self.session.retry = None;
        }
        if speaking {
            if self.session.standby {
                self.stop_mic();
            }
            return;
        }
        if self.session.standby && !self.settings.wake {
            self.stop_mic();
        }
        if self.dictating
            || self.session.standby
            || self.session.retry.is_some_and(|t| t > Instant::now())
        {
            return;
        }
        if self.session.conversation {
            self.start_mic(false);
        } else if self.settings.wake {
            self.start_mic(true);
        }
    }
    pub(super) fn end_conversation(&mut self) {
        self.cancel_work();
        self.discard_capture();
        self.messages.clear();
        self.input.clear();
        self.last_model = None;
        self.session.conversation = false;
        self.session.ended = true;
        self.session.playback.clear();
        self.session.last_command.clear();
        self.status = "Ready".into();
        if self.settings.speak_replies && voice::AVAILABLE {
            self.speak("See you.");
        }
    }
    pub(super) fn hearing_words(&self) -> bool {
        self.dictating && !self.session.heard.is_empty()
    }
    fn recognition(&mut self, ctx: &egui::Context, state: &str, text: String) {
        if self.session.exit_only {
            if commands::exit_during_reply(&text, &self.session.playback) {
                self.end_conversation();
            } else if state == "done" || state == "error" {
                self.stop_mic();
                self.session.retry = None;
            }
            return;
        }
        if state == "error" {
            self.stop_mic();
            if self.session.conversation && text.starts_with("No speech detected") {
                return;
            }
            self.session.conversation = false;
            self.settings.wake = false;
            self.settings.save();
            self.system(text);
            return;
        }
        self.session.recording = state == "recording";
        if self.session.standby {
            if !self.session.ended && intent(&text) == Intent::Goodbye && state == "done" {
                self.end_conversation();
                return;
            }
            if wake_suffix(&text).is_some() {
                self.session.standby = false;
                self.session.ended = false;
                self.session.conversation = true;
                self.session.awakened = true;
                self.dictating = true;
                self.session.changed = Some(Instant::now());
                ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
                if self.loading || self.performing {
                    self.dictating = false;
                    self.cancel_work();
                    self.dictating = true;
                    self.session.awakened = true;
                    self.session.changed = Some(Instant::now());
                }
            } else {
                if state == "done" {
                    if self
                        .session
                        .started
                        .is_some_and(|t| t.elapsed().as_secs() < 3)
                    {
                        self.session.fault_count += 1;
                    } else {
                        self.session.fault_count = 0;
                    }
                    self.stop_mic();
                    if self.session.fault_count >= 3 {
                        self.settings.wake = false;
                        self.settings.save();
                        self.session.fault_count = 0;
                        self.system("Wake paused. Check on-device English dictation.");
                    }
                }
                return;
            }
        }
        let command = if self.session.awakened {
            self.session.turn.update(&text)
        } else {
            text.trim().to_string()
        };
        if self.session.heard != command {
            self.session.heard = command.clone();
            self.session.changed = Some(Instant::now());
        }
        if !command.is_empty()
            && intent(&command) == Intent::Goodbye
            && (state == "done"
                || self
                    .session
                    .changed
                    .is_some_and(|t| t.elapsed() >= Duration::from_millis(450)))
        {
            self.end_conversation();
            return;
        }
        if state == "recording"
            && !command.is_empty()
            && self
                .session
                .changed
                .is_some_and(|t| t.elapsed() > Duration::from_millis(1400))
        {
            voice::record(2);
        }
        if state == "done" {
            self.stop_mic();
            if !command.is_empty() {
                self.task(command);
            }
        }
    }
    pub(super) fn clear_review(&mut self) {
        self.session.local = None;
        self.session.screen_task.clear();
        self.pending = None;
        self.risk_ack = false;
        self.drive = false;
        voice::desktop("clear", "");
    }
    fn confirm(&mut self) {
        self.stop_mic();
        if let Some((op, payload, created)) = self.session.local.take() {
            if created.elapsed().as_secs() > 30 {
                self.clear_review();
                self.answer("Request expired.");
                return;
            }
            let response = if op == "open" {
                voice::desktop("open", &payload)
            } else {
                voice::desktop("approve", "")
            };
            self.answer(response);
        } else if self.pending.is_some() && !self.performing {
            self.drive = true;
            self.approve();
        } else {
            self.answer("Nothing to confirm.");
        }
    }
    fn preview_task(&mut self, command: String) {
        if self.capture.as_ref().is_none_or(|c| c.stale()) {
            self.capture_screen();
        }
        if self.capture.is_some() {
            self.session.screen_task = command;
            self.answer("Review the preview. Say share snapshot to send it to OpenRouter.");
        }
    }
    fn task(&mut self, command: String) {
        if command.trim().is_empty() {
            return;
        }
        self.stop_speaking();
        if self.loading || self.performing {
            self.cancel_work();
        }
        self.session.ended = false;
        let action = intent(&command);
        self.session.last_command = if matches!(&action,Intent::Local(op,_) if op=="type") {
            String::new()
        } else {
            command.clone()
        };
        match action {
            Intent::Goodbye => {
                self.end_conversation();
                return;
            }
            Intent::Stop | Intent::Reject => {
                self.cancel_work();
                self.discard_capture();
                self.system("Stopped");
                return;
            }
            Intent::Confirm => {
                self.confirm();
                return;
            }
            Intent::Share => {
                let prompt = std::mem::take(&mut self.session.screen_task);
                if !prompt.is_empty() && self.capture.is_some() {
                    self.input = prompt;
                    self.send(true);
                } else {
                    self.answer("Tell me what to do with the snapshot first.");
                }
                return;
            }
            _ => {}
        }
        self.clear_review();
        match action {
            Intent::Local(op, text) if voice::AVAILABLE || cfg!(test) => {
                self.discard_capture();
                let result = if op == "open" {
                    format!("review\n{text}")
                } else {
                    voice::desktop(&op, &text)
                };
                if op == "press" && result == "unmatched" {
                    self.preview_task(command);
                    return;
                }
                if let Some(app) = result.strip_prefix("review\n") {
                    let question = match op.as_str() {
                        "open" => format!("Open {app}?"),
                        "press" => format!("Press “{text}” in {app}?"),
                        "type" => format!("Insert this text in {app}?"),
                        _ => format!("{op} in {app}?"),
                    };
                    self.session.local = Some((op, text, Instant::now()));
                    self.answer(if self.session.conversation {
                        format!("{question} Say confirm or cancel.")
                    } else {
                        format!("{question} Confirm or cancel.")
                    });
                } else {
                    self.answer(result);
                }
            }
            Intent::Snapshot => {
                self.capture_screen();
            }
            Intent::Screen | Intent::Question
                if action == Intent::Screen
                    || (self.capture.is_some() && self.status.starts_with("Preview captured")) =>
            {
                self.preview_task(command);
            }
            Intent::Local(ref op, _) if op == "press" => self.preview_task(command),
            Intent::Local(..) | Intent::Screen => {
                self.answer("This command requires the desktop adapter.");
            }
            Intent::Question => {
                self.discard_capture();
                self.input = command;
                self.send(false);
            }
            _ => {}
        }
    }
    fn animate_voice(&self, speaking: bool) -> bool {
        !self.session.ended && (self.dictating || speaking || self.loading || self.performing)
    }
    pub(super) fn controls(&mut self, ui: &mut egui::Ui) {
        if self.settings.typing || !voice::AVAILABLE {
            ui.horizontal(|ui| {
                let w = ui.available_width() - 48.;
                let r = ui.add_sized(
                    [w, 34.],
                    egui::TextEdit::singleline(&mut self.input).hint_text("Type a command"),
                );
                if (r.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter)))
                    || icon(ui, "\u{e08e}", "Run command", INK)
                {
                    self.stop_mic();
                    let text = std::mem::take(&mut self.input);
                    self.task(text);
                }
            });
            ui.add_space(8.);
        }
        let speaking = voice::speak(-2, None) || self.say_child.is_some();
        let active = self.animate_voice(speaking);
        let width = ui.available_width();
        ui.horizontal(|ui| {
            ui.set_min_height(58.);
            ui.add_space(((width - 238.) * 0.5).max(0.));
            ui.add_enabled_ui(
                !self.hearing_words() && !self.loading && !self.performing,
                |ui| {
                    if icon(
                        ui,
                        "\u{e32e}",
                        "Preview primary display",
                        if self.capture.is_some() { TEAL } else { INK },
                    ) {
                        self.clear_review();
                        self.capture_screen();
                    }
                },
            );
            if voice::AVAILABLE {
                let (rect, resp) =
                    ui.allocate_exact_size(egui::vec2(130., 58.), egui::Sense::click());
                let label = if self.dictating {
                    "Finish speaking"
                } else {
                    "Speak · Option-Space"
                };
                resp.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, label));
                let painter = ui.painter();
                let t = ui.input(|i| i.time) as f32;
                if active {
                    ui.ctx().request_repaint_after(Duration::from_millis(33));
                }
                for i in 0..=58 {
                    let f = i as f32 / 58.;
                    let wave = if active {
                        (t * 2.5 + f * 5.).sin() * 0.12
                    } else {
                        0.
                    };
                    let mix = (f.powf(1.7) + wave).clamp(0., 1.);
                    let c = Color32::from_rgb(
                        (15. + 36. * mix) as u8,
                        (29. + 81. * mix) as u8,
                        (62. + 183. * mix) as u8,
                    );
                    let half = 36. + (841. - (i as f32 - 29.).powi(2)).max(0.).sqrt();
                    painter.hline(
                        rect.center().x - half..=rect.center().x + half,
                        rect.top() + i as f32,
                        Stroke::new(1.6, c),
                    );
                }
                if active {
                    for i in -9..=9 {
                        let x = i as f32;
                        let height =
                            2. + (1. - x.abs() / 11.) * (6. + 8. * (t * 5. + x * 0.67).sin().abs());
                        let center = rect.center() + egui::vec2(x * 5., 0.);
                        painter.rect_filled(
                            egui::Rect::from_center_size(center, egui::vec2(2.7, height * 2.)),
                            2,
                            Color32::WHITE,
                        );
                    }
                } else {
                    painter.text(
                        rect.center(),
                        egui::Align2::CENTER_CENTER,
                        "\u{e326}",
                        FontId::proportional(27.),
                        Color32::WHITE,
                    );
                }
                if resp.on_hover_text(label).clicked() {
                    self.toggle_talk();
                }
            }
            if icon(
                ui,
                "\u{e46e}",
                "End conversation",
                if active { RED } else { INK },
            ) {
                self.end_conversation();
            }
        });
        ui.vertical_centered(|ui| {
            let hint = if self.session.ended {
                if self.settings.wake {
                    "Standby · Say “Hey Nephlim”"
                } else {
                    "Microphone off"
                }
            } else if self.dictating && self.session.local.is_some() {
                "Say “confirm” or “cancel”"
            } else if self.dictating {
                "Listening · Say “bye bye” to end"
            } else if self.loading {
                "Working…"
            } else if self.performing {
                "Acting…"
            } else if speaking {
                "Speaking…"
            } else if self.session.standby && !self.session.recording {
                "Starting microphone…"
            } else if self.session.conversation {
                "Conversation active"
            } else if self.session.standby {
                "Listening for “Hey Nephlim”"
            } else if voice::AVAILABLE && self.session.shortcut {
                "Option + Space"
            } else if voice::AVAILABLE {
                "Tap to speak"
            } else {
                "Keyboard mode"
            };
            ui.label(RichText::new(hint).small().color(MUTED));
        });
    }
    pub(super) fn feedback(&mut self, ui: &mut egui::Ui) {
        if self.hearing_words() || (self.dictating && self.messages.is_empty()) {
            ui.vertical_centered(|ui| {
                ui.label(
                    RichText::new(if self.session.heard.is_empty() {
                        "I’m listening…"
                    } else {
                        &self.session.heard
                    })
                    .size(19.)
                    .color(INK),
                );
            });
            return;
        }
        if !self.session.last_command.is_empty() && !self.loading {
            ui.vertical_centered(|ui| {
                ui.label(
                    RichText::new(&self.session.last_command)
                        .small()
                        .color(MUTED),
                );
            });
            ui.add_space(6.);
        }
        if let Some(m) = self.messages.last() {
            if m.role == Role::Assistant {
                ui.scope(|ui| render_markdown(ui, &m.text))
                    .response
                    .on_hover_text(m.model.as_deref().unwrap_or("Nephlim"));
            } else if m.role == Role::System || self.loading {
                ui.vertical_centered(|ui| {
                    ui.label(RichText::new(&m.text).size(16.).color(INK));
                });
            }
        }
        if let Some((op, text, time)) = self.session.local.clone() {
            if op == "type" {
                ui.label(text);
            }
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(time.elapsed().as_secs() <= 30, egui::Button::new("Confirm"))
                    .clicked()
                {
                    self.confirm();
                }
                if ui.button("Cancel").clicked() {
                    self.task("cancel".into());
                }
            });
        }
        if !self.session.screen_task.is_empty() {
            ui.label(&self.session.screen_task);
            if ui.button("Share snapshot with OpenRouter").clicked() {
                self.task("share snapshot".into());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn simulated() -> RustApp {
        let mut app = RustApp::new(Settings {
            wake: true,
            speak_replies: false,
            ..Settings::default()
        });
        app.session.standby = true;
        app
    }
    #[test]
    fn spoken_command_and_followup() {
        let ctx = egui::Context::default();
        let mut app = simulated();
        app.recognition(&ctx, "recording", "earlier speech Hey Nephlim".into());
        assert!(app.dictating);
        app.recognition(
            &ctx,
            "recording",
            "earlier speech Hey Nephlim open Safari".into(),
        );
        app.recognition(
            &ctx,
            "done",
            "earlier speech Hey Nefflin open Safari".into(),
        );
        let review = app.session.local.as_ref().unwrap();
        assert_eq!((&*review.0, &*review.1), ("open", "safari"));
        assert!(app.worker.is_none());
        resume(&mut app);
        app.recognition(&ctx, "done", "Confirm.".into());
        assert!(app.session.local.is_none());
        assert_eq!(
            app.messages.last().unwrap().text,
            "Desktop adapter unavailable"
        );
    }
    fn resume(app: &mut RustApp) {
        app.session.retry = None;
        app.resume_listening(false);
        assert!(app.dictating && !app.session.standby);
    }
    #[test]
    fn continuous_turns_and_goodbye() {
        let ctx = egui::Context::default();
        let mut app = simulated();
        app.recognition(&ctx, "done", "open Safari".into());
        assert!(!app.session.conversation && app.messages.is_empty());
        app.session.standby = true;
        app.recognition(&ctx, "done", "Hey Nephlim".into());
        resume(&mut app);
        app.recognition(&ctx, "done", "Open Notes".into());
        assert!(app.session.local.is_some());
        app.resume_listening(true);
        assert!(!app.dictating);
        resume(&mut app);
        app.recognition(&ctx, "done", "cancel".into());
        resume(&mut app);
        app.recognition(&ctx, "done", "".into());
        resume(&mut app);
        app.recognition(&ctx, "done", "Open Safari".into());
        assert_eq!(app.session.local.as_ref().unwrap().1, "safari");
        resume(&mut app);
        app.recognition(&ctx, "done", "Bye bye!".into());
        assert!(
            !app.session.conversation && app.messages.is_empty() && app.session.local.is_none()
        );
        app.session.retry = None;
        app.resume_listening(false);
        assert!(app.session.standby && !app.dictating);
    }
    #[test]
    fn manual_session_resumes_until_closed() {
        let mut app = RustApp::new(Settings::default());
        app.toggle_talk();
        app.stop_mic();
        app.loading = true;
        app.resume_listening(false);
        assert!(!app.dictating);
        app.loading = false;
        resume(&mut app);
        app.end_conversation();
        app.session.retry = None;
        app.resume_listening(false);
        assert!(!app.dictating && !app.session.standby);
    }
    #[test]
    fn goodbye_is_a_standalone_instruction() {
        for line in [
            "Goodbye.",
            "bye-bye!",
            "Please stop listening",
            "End the conversation",
            "That’s all",
        ] {
            assert_eq!(intent(line), Intent::Goodbye);
        }
        assert_ne!(intent("Type bye bye"), Intent::Goodbye);
        assert_ne!(intent("What does goodbye mean?"), Intent::Goodbye);
    }
}

#[cfg(test)]
mod farewell_tests {
    use super::*;
    #[test]
    fn transcript_variants() {
        for phrase in [
            "Bye, bye.",
            "BYE‑BYE!",
            "Okay, by by",
            "Buy bye",
            "Byebye",
            "Bye… bye Nephilim",
            "Good bye!",
            "Thank you, bye bye.",
        ] {
            assert_eq!(intent(phrase), Intent::Goodbye, "{phrase}");
        }
        for phrase in [
            "type bye bye",
            "buy milk",
            "what is bye bye",
            "bye bye is a song",
            "by",
        ] {
            assert_ne!(intent(phrase), Intent::Goodbye, "{phrase}");
        }
    }
    #[test]
    fn interrupt_discards_in_flight_work() {
        let mut app = RustApp::new(Settings::default());
        app.session.conversation = true;
        app.loading = true;
        app.resume_listening(false);
        assert!(app.session.exit_only);
        let ctx = egui::Context::default();
        app.recognition(&ctx, "recording", "open Safari".into());
        assert!(app.loading && app.session.local.is_none());
        app.recognition(&ctx, "recording", "By, by!".into());
        assert!(
            app.session.ended
                && !app.loading
                && !app.session.conversation
                && !app.session.exit_only
        );
    }
    #[test]
    fn no_playback_echo() {
        assert!(commands::exit_during_reply(
            "Opening Safari goodbye",
            "Opening Safari"
        ));
        assert!(!commands::exit_during_reply(
            "Bye bye",
            "Say bye bye to finish"
        ));
        assert!(commands::exit_during_reply(
            "Opening Safari bye bye",
            "Opening Safari"
        ));
    }
    #[test]
    fn stable_partial_ends_without_waiting_for_final() {
        let mut app = RustApp::new(Settings::default());
        let ctx = egui::Context::default();
        app.session.conversation = true;
        app.recognition(&ctx, "recording", "Bye, bye".into());
        app.session.changed = Some(Instant::now() - Duration::from_millis(600));
        app.recognition(&ctx, "recording", "Bye, bye".into());
        assert!(app.session.ended && !app.session.conversation);
    }
}

#[test]
fn goodbye_resets_session_and_returns_to_wake_only() {
    for phrase in ["Goodbye", "Bye bye"] {
        let ctx = egui::Context::default();
        let mut app = RustApp::new(Settings {
            wake: true,
            speak_replies: false,
            ..Settings::default()
        });
        app.session.standby = true;
        app.recognition(&ctx, "done", "Hey Nephlim".into());
        app.session.retry = None;
        app.resume_listening(false);
        app.recognition(&ctx, "done", phrase.into());
        assert!(app.session.ended && !app.session.conversation && app.settings.wake);
        assert!(
            !app.animate_voice(true),
            "the spoken acknowledgment must not animate"
        );
        app.session.retry = None;
        app.resume_listening(false);
        app.recognition(&ctx, "done", "open Safari".into());
        assert!(app.session.ended && app.session.local.is_none() && app.worker.is_none());
        assert!(!app.animate_voice(false));
        app.session.retry = None;
        app.resume_listening(false);
        app.recognition(&ctx, "recording", "Hey Nephlim".into());
        assert!(app.animate_voice(false));
    }
}

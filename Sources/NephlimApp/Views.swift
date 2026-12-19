import SwiftUI
import AppKit

// MARK: - Theme (DESIGN.md: warm paper, ink, teal; dark-mode aware)

enum Theme {
    static let paper = Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(red: 0.085, green: 0.09, blue: 0.10, alpha: 1)
        }
        return NSColor(red: 0.969, green: 0.945, blue: 0.914, alpha: 1)
    }))
    static let teal = Color(red: 0.0, green: 0.45, blue: 0.42)
    static let tealSoft = Color(red: 0.0, green: 0.45, blue: 0.42).opacity(0.14)
    static let card = Color(nsColor: .controlBackgroundColor)
}

/// Asymmetric teal waveform identifying the assistant.
struct Waveform: View {
    var barHeights: [CGFloat] = [8, 20, 12, 30, 16, 38, 22, 10]
    var color: Color = Theme.teal

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(barHeights.enumerated()), id: \.offset) { _, height in
                Capsule()
                    .fill(color)
                    .frame(width: 3.5, height: height)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Applies floating/normal window level from settings.
struct FloatingWindowAccessor: NSViewRepresentable {
    let floating: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.level = floating ? .floating : .normal
        }
    }
}

// MARK: - Main window

struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                chatColumn
                Divider()
                InspectorView()
                    .frame(width: 350)
            }
            Divider()
            composer
        }
        .background {
            ZStack {
                Theme.paper
                FloatingWindowAccessor(floating: settings.floatingWindow)
            }
        }
        .frame(minWidth: 920, minHeight: 620)
        .onAppear { state.refreshPermissions() }
        .onKeyPress(keys: [.escape]) { _ in
            state.handleEscape()
            return .handled
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Waveform()
            VStack(alignment: .leading, spacing: 1) {
                Text("Nephlim")
                    .font(.headline)
                Text("Ask about the current window, review every step, approve each action")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if state.isLoading || state.isCapturing || state.isPerforming {
                ProgressView()
                    .controlSize(.small)
            }
            Text(state.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let model = state.lastModel {
                Text(model)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Button(role: .destructive) {
                state.emergencyStop()
            } label: {
                Label("Emergency stop", systemImage: "octagon.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Discard queued work, approvals and preview; stop voice. (Esc Esc also works.)")

            Button {
                openSettings()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var chatColumn: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(state.messages) { message in
                            ChatBubble(message: message)
                                .id(message.id)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: state.messages.count) { _, _ in
                    guard let last = state.messages.last else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
                .onAppear {
                    guard let last = state.messages.last else { return }
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
        .frame(minWidth: 440)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.pendingCapture != nil {
                Label("Local preview kept above — it is sent to the model only if you press “Ask about this screen” in the inspector.",
                      systemImage: "camera.viewfinder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if state.isListening {
                Label("Listening on-device… tap the mic again to stop.", systemImage: "record.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    state.toggleListening()
                } label: {
                    Image(systemName: state.isListening ? "mic.slash.fill" : "mic.fill")
                        .foregroundStyle(state.isListening ? Color.red : Theme.teal)
                }
                .buttonStyle(.borderless)
                .help("Push-to-talk dictation (⇧⌘M). Text input always remains available.")
                .keyboardShortcut("m", modifiers: [.command, .shift])

                TextField("Ask about this window, or type what to do…", text: $state.inputText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { state.send(includeScreenshot: false) }

                Button {
                    state.captureScreen()
                } label: {
                    Label("Capture screen", systemImage: "camera")
                }
                .buttonStyle(.bordered)
                .disabled(state.isCapturing || state.isLoading || state.isPerforming)
                .help("Capture a local preview of the main screen (excluding Nephlim). Nothing is sent yet.")

                if state.isLoading {
                    Button(role: .cancel) {
                        state.cancelCurrentWork()
                    } label: {
                        Label("Stop", systemImage: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .keyboardShortcut(".", modifiers: [.command])
                    .help("Cancel the current request (⌘.). Late replies are discarded.")
                } else {
                    Button {
                        state.send(includeScreenshot: false)
                    } label: {
                        Label(state.pendingCapture != nil ? "Send text only" : "Send", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.teal)
                    .disabled(state.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.isPerforming)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .help("Send only this text to the model. ⌘↩")
                }
            }
            Text("Esc = cancel · Esc Esc = emergency stop · ⌘. = stop · ⇧⌘M = dictation · Nothing is clicked without approval in the inspector.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Theme.card)
    }
}

// MARK: - Chat bubble

private struct ChatBubble: View {
    let message: ChatMessage
    @EnvironmentObject private var state: AppState

    var body: some View {
        switch message.role {
        case .system:
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Spacer(minLength: 40)
            }
        case .user:
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 2) {
                    bubbleText(message.text)
                        .background(Theme.tealSoft)
                    timestamp
                }
            }
        case .assistant:
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top, spacing: 6) {
                        Waveform(barHeights: [6, 14, 9, 18, 11], color: Theme.teal)
                            .padding(.top, 3)
                        bubbleText(message.text)
                            .background(Theme.card)
                        Button {
                            state.speak(message.text)
                        } label: {
                            Image(systemName: "speaker.wave.2.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.teal)
                        .help("Speak this reply")
                    }
                    HStack(spacing: 6) {
                        timestamp
                        if let model = message.model {
                            Text(model)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Spacer(minLength: 60)
            }
        }
    }

    private func bubbleText(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
            )
    }

    private var timestamp: some View {
        Text(message.timestamp, style: .time)
            .font(.caption2)
            .foregroundStyle(.tertiary)
    }
}

// MARK: - Inspector (current screen + review state, above the composer)

private struct InspectorView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenSection()
                Divider()
                ActionSection()
                Divider()
                PermissionsSection()
                Divider()
                SessionSection()
                Divider()
                ModelSection()
            }
            .padding(12)
        }
        .background(Theme.card.opacity(0.55))
    }
}

private func sectionTitle(_ title: String, _ icon: String) -> some View {
    Label(title, systemImage: icon)
        .font(.subheadline.weight(.semibold))
}

private struct ScreenSection: View {
    @EnvironmentObject private var state: AppState
    @State private var showFullPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Current screen", "camera.viewfinder")

            Button {
                state.captureScreen()
            } label: {
                Label(state.isCapturing ? "Capturing…" : "Capture screen (local preview only)",
                      systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(Theme.teal)
            .disabled(state.isCapturing || state.isLoading || state.isPerforming)

            if let capture = state.pendingCapture {
                let marker: CGPoint? = (state.pendingAction?.capture.id == capture.id)
                    ? CGPoint(x: state.pendingAction!.action.x, y: state.pendingAction!.action.y)
                    : nil
                let markerLabel: String? = state.pendingAction.map {
                    "\($0.action.label) \($0.action.verb == "scroll" ? "" : "")\(Int($0.action.x * 1000)), \(Int($0.action.y * 1000))"
                }

                MarkerPreview(image: capture.previewImage, normalizedPoint: marker, label: markerLabel, height: 190)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(capture.frame.owner) · window #\(capture.frame.window)")
                        .font(.caption.weight(.medium))
                    Text("Captured \(capture.frame.time, style: .time) · \(Int(capture.ageSeconds))s ago · \(capture.frame.jpeg.count / 1024) KB JPEG")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if capture.isStale {
                        Text("Stale preview — capture again before sending or approving.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                }

                HStack {
                    Button {
                        state.send(includeScreenshot: true)
                    } label: {
                        Label("Ask about this screen — sends image", systemImage: "paperplane.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.teal)
                    .disabled(state.isLoading
                              || state.isPerforming
                              || capture.isStale
                              || state.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Explicitly sends this exact captured frame plus your typed question. Requires a question in the composer.")

                    Button(role: .destructive) {
                        state.discardCapture()
                    } label: {
                        Label("Discard", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    showFullPreview = true
                } label: {
                    Label("View full preview", systemImage: "arrow.up.left.and.arrow.down.right.magnifyingglass")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .sheet(isPresented: $showFullPreview) {
                    VStack(spacing: 10) {
                        MarkerPreview(image: capture.previewImage, normalizedPoint: marker, label: markerLabel, height: 480)
                        Text("\(capture.frame.owner) · window #\(capture.frame.window) · captured \(capture.frame.time, style: .time)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Close") { showFullPreview = false }
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding(16)
                    .frame(minWidth: 640)
                }
            } else {
                Text("No screen captured. Capture creates a local preview only — nothing leaves this Mac until you press “Ask about this screen.”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ActionSection: View {
    @EnvironmentObject private var state: AppState
    @State private var riskReviewed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Proposed action", "cursorarrow.click")
            if let pending = state.pendingAction {
                VStack(alignment: .leading, spacing: 4) {
                    Label(pending.action.label, systemImage: iconName(for: pending.action.verb))
                        .font(.body.weight(.semibold))
                    if pending.action.verb == "scroll" {
                        row("Scroll amount", "\(pending.action.dy) line(s) (\(pending.action.dy > 0 ? "up" : "down"))")
                    }
                    row("Target", "x \(Int(pending.action.x * 1000)), y \(Int(pending.action.y * 1000)) (0–1000, top-left)")
                    row("Window", "\(pending.capture.frame.owner) · #\(pending.capture.frame.window)")
                    row("Your request", pending.prompt)
                    row("Frame expires in", "\(pending.secondsUntilExpiry)s")

                    if pending.action.risk.isEmpty {
                        Label("No risk flag from the safety rules.", systemImage: "checkmark.shield")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Risk flag: “\(pending.action.risk)”", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Toggle("I reviewed this risky action (“\(pending.action.risk)”)", isOn: $riskReviewed)
                            .font(.caption)
                    }

                    validationView(pending.validation)

                    if pending.isExpired {
                        Label("Expired with its frame. Capture and ask again.", systemImage: "timer.badge.xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }

                    HStack {
                        Button {
                            state.approveAction(riskReviewed: riskReviewed)
                        } label: {
                            Label(state.isPerforming ? "Performing…" : "Approve & perform (\(pending.action.label))",
                                  systemImage: "checkmark.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.teal)
                        .disabled(state.isPerforming
                                  || state.isLoading
                                  || pending.isExpired
                                  || pending.validation.isBlocked
                                  || (!pending.action.risk.isEmpty && !riskReviewed))

                        Button(role: .destructive) {
                            state.rejectAction()
                        } label: {
                            Label("Reject", systemImage: "xmark.circle")
                        }
                        .buttonStyle(.bordered)
                        .disabled(state.isPerforming)
                    }
                    Text("Approval is bound to this exact frame, target and action. Focus, window, the unchanged patch and mouse position are re-checked immediately before any input. Esc Esc discards this approval.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text("No proposed action. If the model proposes one, it appears here for review — nothing is performed without your approval. Safety rules: prompt deny-list in the worker, plus the local target check (secure/sensitive controls are blocked).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: state.pendingAction?.id) { _, _ in
            riskReviewed = false
        }
    }

    private func iconName(for verb: String) -> String {
        switch verb {
        case "click": return "cursorarrow.click"
        case "scroll": return "scroll"
        default: return "move"
        }
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(key + ":")
                .font(.caption.weight(.semibold))
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func validationView(_ validation: TargetValidation) -> some View {
        if let blocked = validation.blockedReason {
            Label(blocked, systemImage: "hand.raised.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
        } else {
            if let warning = validation.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Label(validation.summary.hasPrefix("Target") || validation.role != nil
                  ? "Local target check passed. \(validation.summary)"
                  : "Local check done. \(validation.summary)",
                  systemImage: "checkmark.shield.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct PermissionsSection: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle("Permissions", "lock.shield")
                Spacer()
                Button("Refresh") { state.refreshPermissions() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            permRow("Screen Recording", ok: state.permissions.screenRecording,
                    detail: state.permissions.screenRecording ? "Granted" : "System Settings → Privacy → Screen Recording → Nephlim")
            permRow("Accessibility", ok: state.permissions.accessibility,
                    detail: state.permissions.accessibility ? "Trusted" : "System Settings → Privacy → Accessibility → Nephlim")
            permRow("Microphone", text: state.permissions.microphone)
            permRow("Speech Recognition", text: state.permissions.speech)
            Text("Permissions belong to the running app identity (SwiftPM dev binary now; the signed .app later).")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func permRow(_ name: String, ok: Bool, detail: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.caption.weight(.medium))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func permRow(_ name: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: text.hasPrefix("Authorized") ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(text.hasPrefix("Authorized") ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.caption.weight(.medium))
                Text(text).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SessionSection: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Session", "switch.2")
            HStack(spacing: 8) {
                Button {
                    state.cancelCurrentWork()
                } label: {
                    Label("Cancel work", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(".", modifiers: [.command])
                .help("Cancel loading/listening/speaking (⌘.). Late replies are discarded.")

                Button(role: .destructive) {
                    state.emergencyStop()
                } label: {
                    Label("Emergency stop", systemImage: "octagon.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .help("Also discards the pending approval and captured preview.")
            }
            HStack(spacing: 8) {
                Button {
                    state.stopSpeaking()
                } label: {
                    Label("Stop speaking", systemImage: "speaker.wave.2.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!state.isSpeaking)

                Button(role: .destructive) {
                    state.clearChat()
                } label: {
                    Label("Clear chat", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

private struct ModelSection: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Model", "cpu")
            row("Preferred", settings.preferredModel.isEmpty ? "Automatic (first eligible)" : settings.preferredModel)
            row("Last reply", state.lastModel ?? "—")
            Text("Free allowlist — the worker re-checks pricing/vision/tools live and never falls back to a paid model:")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            ForEach(AppSettings.allowedModels, id: \.self) { model in
                Text(model)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Text("Credential is read at request time from ~/.local/share/opencode/auth.json and is never bundled or printed.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.top, 2)
        }
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(key + ":")
                .font(.caption.weight(.semibold))
                .frame(width: 76, alignment: .leading)
            Text(value)
                .font(.caption)
                .lineLimit(2)
        }
    }
}

// MARK: - Preview with normalized-coordinate marker

struct MarkerPreview: View {
    let image: NSImage
    /// Normalized 0...1 (0 = top-left), matching the worker/Action convention.
    var normalizedPoint: CGPoint?
    var label: String?
    var height: CGFloat = 190

    var body: some View {
        GeometryReader { geo in
            let fitted = Self.fittedRect(container: geo.size, imageSize: image.size)
            ZStack {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)

                if let point = normalizedPoint {
                    let center = CGPoint(x: fitted.minX + point.x * fitted.width,
                                         y: fitted.minY + point.y * fitted.height)
                    marker(at: center)
                }
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
        )
    }

    static func fittedRect(container: CGSize, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(x: (container.width - width) / 2,
                      y: (container.height - height) / 2,
                      width: width, height: height)
    }

    @ViewBuilder
    private func marker(at center: CGPoint) -> some View {
        ZStack {
            Circle()
                .stroke(Color.red, lineWidth: 2.5)
                .frame(width: 30, height: 30)
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.red)
            if let label {
                Text(label)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.red)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .offset(y: center.y < 34 ? 26 : -26)
            }
        }
        .position(center)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Form {
            Section("Replies & voice") {
                Toggle("Speak replies automatically", isOn: $settings.speakReplies)
                Text("Uses the system voice. You can also speak a single reply with the speaker button on any assistant message.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Requests") {
                Toggle("Include chat history (text requests, last 8 messages)", isOn: $settings.includeHistory)
                Picker("Worker timeout", selection: $settings.timeoutSeconds) {
                    Text("30 seconds").tag(30)
                    Text("60 seconds").tag(60)
                    Text("90 seconds").tag(90)
                    Text("120 seconds").tag(120)
                }
                Picker("Preferred model", selection: $settings.preferredModel) {
                    Text("Automatic — first eligible free model").tag("")
                    ForEach(AppSettings.allowedModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
                Text("Selection stays inside the free allowlist. The worker re-validates every request against the live OpenRouter catalog (zero prompt/completion price, vision input, tool support) and never silently retries with a paid model or resends a screenshot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Window") {
                Toggle("Floating window (stays above other apps)", isOn: $settings.floatingWindow)
                Text("The app hides itself again around approved actions regardless of this setting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Credential") {
                Text("OpenRouter uses the existing Super OpenCode credential in ~/.local/share/opencode/auth.json, read at request time. It is never copied, printed or bundled with the app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
    }
}

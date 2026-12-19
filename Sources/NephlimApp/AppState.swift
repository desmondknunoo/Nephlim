import AppKit
import AVFoundation
import Speech

// MARK: - Settings

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    static let allowedModels: [String] = [
        "nvidia/nemotron-3.5-super-vl:free",
        "google/gemma-4-31b-it:free",
        "google/gemma-4-26b-a4b-it:free"
    ]

    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "speakReplies") }
    }
    @Published var includeHistory: Bool {
        didSet { UserDefaults.standard.set(includeHistory, forKey: "includeHistory") }
    }
    @Published var floatingWindow: Bool {
        didSet { UserDefaults.standard.set(floatingWindow, forKey: "floatingWindow") }
    }
    @Published var timeoutSeconds: Int {
        didSet { UserDefaults.standard.set(timeoutSeconds, forKey: "timeoutSeconds") }
    }
    /// "" = automatic (first eligible free model in allowlist order).
    @Published var preferredModel: String {
        didSet { UserDefaults.standard.set(preferredModel, forKey: "preferredModel") }
    }

    private init() {
        let defaults = UserDefaults.standard
        speakReplies = defaults.object(forKey: "speakReplies") as? Bool ?? false
        includeHistory = defaults.object(forKey: "includeHistory") as? Bool ?? true
        floatingWindow = defaults.object(forKey: "floatingWindow") as? Bool ?? true
        let timeout = defaults.object(forKey: "timeoutSeconds") as? Int ?? 60
        timeoutSeconds = [30, 60, 90, 120].contains(timeout) ? timeout : 60
        let preferred = defaults.string(forKey: "preferredModel") ?? ""
        preferredModel = AppSettings.allowedModels.contains(preferred) ? preferred : ""
    }
}

// MARK: - Chat / capture / action models

enum ChatRole {
    case user, assistant, system

    var historyRole: String {
        switch self {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }

    var displayName: String {
        switch self {
        case .user: return "You"
        case .assistant: return "Nephlim"
        case .system: return "System"
        }
    }
}

struct ChatMessage: Identifiable {
    let id = UUID()
    let role: ChatRole
    let text: String
    var model: String?
    let timestamp = Date()
}

struct CaptureContext: Identifiable {
    let id = UUID()
    let frame: Frame
    let previewImage: NSImage
    let jpegBase64: String

    init(frame: Frame) {
        self.frame = frame
        self.previewImage = NSImage(cgImage: frame.image,
                                    size: NSSize(width: frame.image.width, height: frame.image.height))
        self.jpegBase64 = frame.jpeg.base64EncodedString()
    }

    var ageSeconds: TimeInterval { Date().timeIntervalSince(frame.time) }
    var isStale: Bool { ageSeconds >= 120 }
}

struct PendingAction: Identifiable {
    let id = UUID()
    let action: Action
    let capture: CaptureContext
    let prompt: String
    let createdAt = Date()
    var validation: TargetValidation

    var isExpired: Bool { Date().timeIntervalSince(capture.frame.time) >= 120 }
    var secondsUntilExpiry: Int { max(0, Int(120 - Date().timeIntervalSince(capture.frame.time))) }
}

struct PermissionsSnapshot {
    var screenRecording: Bool
    var accessibility: Bool
    var microphone: String
    var speech: String

    static func current() -> PermissionsSnapshot {
        let mic: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = "Authorized"
        case .denied, .restricted: mic = "Denied — enable in System Settings"
        case .notDetermined: mic = "Not asked yet"
        @unknown default: mic = "Unknown"
        }
        let speech: String
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = "Authorized"
        case .denied, .restricted: speech = "Denied — enable in System Settings"
        case .notDetermined: speech = "Not asked yet"
        @unknown default: speech = "Unknown"
        }
        return PermissionsSnapshot(
            screenRecording: CGPreflightScreenCaptureAccess(),
            accessibility: TargetInspector.isAccessibilityTrusted(),
            microphone: mic,
            speech: speech)
    }
}

extension Voice {
    func speakText(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: "com.apple.voice.compact.en-US.Samantha") ?? AVSpeechSynthesisVoice(language: "en-US")
        speaker.speak(utterance)
    }
}

// MARK: - App state controller

@MainActor
final class AppState: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var inputText: String = ""
    @Published var isLoading: Bool = false
    @Published var isCapturing: Bool = false
    @Published var isPerforming: Bool = false
    @Published var isListening: Bool = false
    @Published var isSpeaking: Bool = false
    @Published var statusText: String = "Ready"
    @Published var lastModel: String?
    @Published var pendingCapture: CaptureContext?
    @Published var pendingAction: PendingAction?
    @Published var permissions = PermissionsSnapshot.current()

    let settings = AppSettings.shared
    private let worker = WorkerClient.shared
    private let voice = Voice()

    private var generation = 0
    private var sendTask: Task<Void, Never>?
    private var performTask: Task<Void, Never>?
    private var listenTask: Task<Void, Never>?
    private var speakPollTask: Task<Void, Never>?
    private var listenGeneration = 0
    private var lastEscapeAt: Date?

    init() {
        append(role: .system,
               text: "Text chat is ready. To use the screen: press Capture screen, review the local preview, type what you want, then press “Ask about this screen” — the image is only sent after that explicit press. Model-proposed actions appear for review and are never performed without your approval.")
    }

    // MARK: helpers

    func append(role: ChatRole, text: String, model: String? = nil) {
        messages.append(ChatMessage(role: role, text: text, model: model))
    }

    func refreshPermissions() {
        permissions = .current()
    }

    private func historyJSON() -> String? {
        let prior = messages.filter { $0.role != .system }.suffix(8)
        let dicts = prior.map { ["role": $0.role.historyRole, "content": $0.text] }
        guard let data = try? JSONSerialization.data(withJSONObject: dicts),
              let string = String(data: data, encoding: .utf8) else { return nil }
        return string
    }

    // MARK: sending

    func send(includeScreenshot: Bool) {
        guard !isLoading, !isPerforming else { return }
        let prompt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            statusText = includeScreenshot
                ? "Type what to ask about the captured screen first."
                : "Type a question first."
            return
        }
        let captureForRequest: CaptureContext?
        if includeScreenshot {
            guard let pendingCapture, !pendingCapture.isStale else {
                append(role: .system, text: "No fresh preview to send. Capture the screen again first.")
                return
            }
            captureForRequest = pendingCapture
        } else {
            captureForRequest = nil
        }

        // History is built *before* appending this turn (the worker appends
        // the new user prompt itself) and only for text requests.
        let history = (!includeScreenshot && settings.includeHistory) ? historyJSON() : nil
        let frameBase64 = captureForRequest?.jpegBase64
        let preferred = settings.preferredModel.isEmpty ? nil : settings.preferredModel
        let timeout = settings.timeoutSeconds

        generation += 1
        let gen = generation
        append(role: .user, text: prompt)
        inputText = ""
        isLoading = true
        statusText = includeScreenshot
            ? "Sending approved screenshot + prompt to the model…"
            : "Asking the model…"

        sendTask = Task { [weak self] in
            guard let self else { return }
            do {
                let response = try await self.worker.send(
                    prompt: prompt, frameBase64: frameBase64, historyJSON: history,
                    preferredModel: preferred, timeoutSeconds: timeout)
                guard gen == self.generation else { return } // late reply: discard
                self.handle(response, prompt: prompt, captureForRequest: captureForRequest)
            } catch is CancellationError {
                guard gen == self.generation else { return }
                self.append(role: .system, text: "Request cancelled. Nothing further was sent.")
            } catch {
                guard gen == self.generation else { return }
                self.append(role: .system, text: "Request failed: \(error.localizedDescription)")
            }
            if gen == self.generation {
                self.isLoading = false
                if self.statusText.hasPrefix("Sending") || self.statusText.hasPrefix("Asking") {
                    self.statusText = "Ready"
                }
            }
        }
    }

    private func handle(_ response: WorkerResponse, prompt: String, captureForRequest: CaptureContext?) {
        if let error = response.error {
            append(role: .system, text: "Model error [\(error.code)]: \(error.message)")
            if let text = response.result?["text"], !text.isEmpty {
                append(role: .assistant, text: text, model: response.result?["model"])
            }
            return
        }
        guard let result = response.result else {
            append(role: .system, text: "Empty response from worker.")
            return
        }
        let text = result["text"] ?? "(empty reply)"
        let model = result["model"]
        lastModel = model
        append(role: .assistant, text: text, model: model)

        if let proposed = Action(result) {
            if let captureForRequest {
                let validation = TargetInspector.validate(action: proposed, frame: captureForRequest.frame)
                pendingAction = PendingAction(action: proposed, capture: captureForRequest,
                                              prompt: prompt, validation: validation)
                append(role: .system,
                       text: "Proposed: \(proposed.label) at (\(Int(proposed.x * 1000)), \(Int(proposed.y * 1000))). Review it in the inspector — no input has been sent.")
            } else {
                append(role: .system, text: "Model returned an action without a screenshot context; ignored.")
            }
        } else if result["action"] != nil {
            append(role: .system, text: "Model proposed an action, but local validation rejected its format. No action taken.")
        }

        if settings.speakReplies {
            speak(text)
        }
    }

    // MARK: capture

    func captureScreen() {
        guard !isCapturing, !isLoading else { return }
        isCapturing = true
        statusText = "Capturing screen (local preview only)…"
        Task { [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }
            do {
                let frame = try await Frame.capture()
                // A fresh capture invalidates any earlier approval.
                self.pendingCapture = CaptureContext(frame: frame)
                self.pendingAction = nil
                self.refreshPermissions()
                self.append(role: .system,
                            text: "Captured \(frame.owner) (window #\(frame.window)). Local preview only — nothing has been sent. Type your question, then press “Ask about this screen” to send this exact frame.")
                self.statusText = "Preview captured — not sent yet"
            } catch {
                self.append(role: .system, text: "Capture failed: \(error.localizedDescription)")
                self.statusText = "Ready"
                self.refreshPermissions()
            }
        }
    }

    func discardCapture() {
        pendingCapture = nil
        pendingAction = nil
        statusText = "Preview discarded"
        append(role: .system, text: "Captured preview discarded. Nothing was sent.")
    }

    // MARK: action approval

    func approveAction(riskReviewed: Bool) {
        guard !isPerforming else { return }
        guard let pending = pendingAction else { return }
        guard pendingCapture?.id == pending.capture.id else {
            append(role: .system, text: "Approval is no longer bound to this frame. Capture again.")
            pendingAction = nil
            return
        }
        guard !pending.isExpired else {
            append(role: .system, text: "This proposal expired with its frame. Capture again.")
            pendingAction = nil
            pendingCapture = nil
            return
        }
        // Re-validate the live target at approval time, not just at proposal time.
        var fresh = TargetInspector.validate(action: pending.action, frame: pending.capture.frame)
        if fresh.blockedReason == nil, let oldWarning = pending.validation.warning {
            fresh.warning = oldWarning
        }
        pendingAction?.validation = fresh
        guard !fresh.isBlocked else {
            append(role: .system, text: "Not performed — \(fresh.blockedReason ?? "blocked by local validation" )")
            return
        }
        if !pending.action.risk.isEmpty && !riskReviewed {
            append(role: .system, text: "Not performed — tick “I reviewed this risky action” first.")
            return
        }

        let action = pending.action
        let capture = pending.capture
        let actionID = pending.id
        isPerforming = true
        statusText = "Performing approved action…"
        performTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isPerforming = false }
            do {
                try await action.perform(capture.frame)
                guard self.pendingAction?.id == actionID || self.pendingCapture?.id == capture.id else { return }
                self.append(role: .system,
                            text: "Performed \(action.label) at (\(Int(action.x * 1000)), \(Int(action.y * 1000))) on \(capture.frame.owner). Focus, window, patch and mouse position were re-checked immediately before input.")
                self.pendingAction = nil
                self.statusText = "Ready"
            } catch is CancellationError {
                self.append(role: .system, text: "Action cancelled before input completed.")
                self.pendingAction = nil
                self.statusText = "Ready"
            } catch {
                self.append(role: .system, text: "Action not performed: \(error.localizedDescription)")
                self.pendingAction = nil
                self.statusText = "Ready"
            }
            self.refreshPermissions()
        }
    }

    func rejectAction() {
        guard pendingAction != nil else { return }
        pendingAction = nil
        append(role: .system, text: "Proposed action rejected. No input was sent.")
        statusText = "Action rejected"
    }

    // MARK: voice

    func toggleListening() {
        if isListening {
            stopListening()
            statusText = "Dictation stopped — review the text, then Send."
            return
        }
        listenGeneration += 1
        let gen = listenGeneration
        isListening = true
        statusText = "Listening (on-device)… tap the mic to stop"
        listenTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.voice.listen { [weak self] transcript, finished in
                    Task { @MainActor [weak self] in
                        guard let self, gen == self.listenGeneration else { return }
                        if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.inputText = transcript
                        }
                        if finished {
                            self.isListening = false
                            self.statusText = transcript.isEmpty
                                ? "Listening ended with no speech. Text input remains available."
                                : "Dictation finished — review the text, then Send."
                        }
                    }
                }
            } catch {
                guard gen == self.listenGeneration else { return }
                self.isListening = false
                self.append(role: .system, text: "Voice input unavailable: \(error.localizedDescription)")
                self.statusText = "Ready"
            }
            self.refreshPermissions()
        }
    }

    private func stopListening() {
        listenGeneration += 1
        // Cancels a still-pending permission request too: Voice.listen
        // checks Task cancellation before starting the engine, so granting
        // a prompt after stopping cannot start the mic unexpectedly.
        listenTask?.cancel()
        voice.stop()
        isListening = false
    }

    func speak(_ text: String) {
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return }
        voice.speaker.stopSpeaking(at: .immediate)
        voice.speakText(spoken)
        isSpeaking = true
        speakPollTask?.cancel()
        speakPollTask = Task { [weak self] in
            while let self, self.voice.speaker.isSpeaking {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { break }
            }
            self?.isSpeaking = false
        }
    }

    func stopSpeaking() {
        voice.speaker.stopSpeaking(at: .immediate)
        speakPollTask?.cancel()
        isSpeaking = false
    }

    // MARK: cancel / emergency stop

    /// Single cancel: stops loading/listening/speaking, discards late replies.
    /// Keeps the captured preview and any pending approval for re-review.
    func cancelCurrentWork() {
        let wasActive = isLoading || isListening || isSpeaking
        generation += 1
        sendTask?.cancel()
        worker.cancelCurrent()
        if isListening { stopListening() }
        stopSpeaking()
        if wasActive {
            append(role: .system, text: "Cancelled. Any late reply will be discarded.")
        }
        isLoading = false
        statusText = "Cancelled"
    }

    /// Emergency stop: everything above, plus discard the pending approval
    /// and the captured preview, and cancel an in-flight approved action.
    func emergencyStop() {
        performTask?.cancel()
        generation += 1
        sendTask?.cancel()
        worker.cancelCurrent()
        if isListening { stopListening() }
        stopSpeaking()
        pendingAction = nil
        pendingCapture = nil
        isLoading = false
        isPerforming = false
        lastEscapeAt = nil
        statusText = "Emergency stop"
        append(role: .system, text: "Emergency stop: queued work, approvals and the captured preview were discarded. No further input will be sent.")
    }

    /// Esc once = cancel current work. Esc twice quickly = emergency stop.
    func handleEscape() {
        let now = Date()
        if let lastEscapeAt, now.timeIntervalSince(lastEscapeAt) < 0.7 {
            emergencyStop()
        } else {
            lastEscapeAt = now
            cancelCurrentWork()
        }
    }

    func clearChat() {
        generation += 1
        sendTask?.cancel()
        worker.cancelCurrent()
        messages = []
        pendingAction = nil
        lastModel = nil
        isLoading = false
        statusText = "Ready"
        append(role: .system, text: "Chat cleared.")
    }
}

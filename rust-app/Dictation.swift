import Foundation
import Speech
import AVFoundation

// Only the macOS main thread reads or mutates this session.
private final class Recorder {
    var engine: AVAudioEngine?
    var request: SFSpeechAudioBufferRecognitionRequest?
    var task: SFSpeechRecognitionTask?
    var recognizer: SFSpeechRecognizer?
    var standby = false
    var text = ""
    var state = "waiting"
    var error = ""

    func start() {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard current === self else { return }
                guard status == .authorized else { self.fail("Allow Speech Recognition for Nephlim in System Settings → Privacy & Security."); return }
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        guard current === self else { return }
                        guard granted else { self.fail("Allow Microphone for Nephlim in System Settings → Privacy & Security."); return }
                        self.record()
                    }
                }
            }
        }
    }
    func record() {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.supportsOnDeviceRecognition else {
            fail("Enable English (US) Dictation in System Settings → Keyboard."); return
        }
        self.recognizer = recognizer
        let audio = AVAudioEngine()
        let node = audio.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { fail("Choose a microphone in Sound settings."); return }
        let stream = SFSpeechAudioBufferRecognitionRequest()
        stream.contextualStrings = ["Hey Nephlim", "Nephlim", "Bye bye", "Goodbye", "Stop listening"]
        stream.requiresOnDeviceRecognition = true
        stream.shouldReportPartialResults = true
        request = stream
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in stream.append(buffer) }
        engine = audio
        do { try audio.start() } catch { fail("Cannot start microphone. Check your input device."); return }
        state = "recording"
        task = recognizer.recognitionTask(with: stream) { result, error in
            DispatchQueue.main.async {
                guard current === self, self.state == "recording" || self.state == "finishing" else { return }
                if let spoken = result?.bestTranscription.formattedString, !spoken.isEmpty { self.text = spoken }
                if result?.isFinal == true || error != nil {
                    self.complete()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.finish() }
    }
    func halt() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        request?.endAudio()
        request = nil
    }
    func finish() {
        guard state == "recording" else { return }
        state = "finishing"
        halt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.state == "finishing" { self?.complete() }
        }
    }
    func complete() {
        if text.isEmpty && !standby { fail("No speech detected. Check your microphone and English (US) Dictation."); return }
        state = "done"
        halt()
        task?.cancel()
        task = nil
    }
    func fail(_ message: String) {
        error = message
        state = "error"
        halt()
        task?.cancel()
        task = nil
    }
}
private var current: Recorder?
@_cdecl("nephlim_voice")
public func voice(_ command: Int32, _ output: UnsafeMutablePointer<CChar>, _ size: Int32) {
    guard Thread.isMainThread, size > 0 else { return }
    if command == 3 || command == 1 || command == 4 {
        current?.fail("")
        current = nil
    }
    if command == 1 || command == 4 {
        guard Bundle.main.object(forInfoDictionaryKey:"NSMicrophoneUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey:"NSSpeechRecognitionUsageDescription") != nil else { return }
        current = Recorder()
        current?.standby = command == 4
        current?.start()
    }
    if command == 2 { current?.finish() }
    guard let session = current else { return }
    let data = session.state + "\n" + (session.error.isEmpty ? session.text : session.error)
    _ = data.withCString { strlcpy(output, $0, Int(size)) }
}

private let speaker = AVSpeechSynthesizer()
@_cdecl("nephlim_speak")
public func speak(_ selection: Int32, _ text: UnsafePointer<CChar>?) -> Int32 {
    guard Thread.isMainThread else { return 0 }
    if selection == -2 { return speaker.isSpeaking ? 1 : 0 }
    speaker.stopSpeaking(at: .immediate)
    guard let text else { return 0 }
    let message = AVSpeechUtterance(string: String(cString: text))
    let presets: [(String, String)] = [
        ("com.apple.voice.compact.en-US.Samantha", "en-US"),
        ("com.apple.siri.natural.Nora", "en-US"),
        ("com.apple.siri.natural.en-GB-C", "en-GB"),
        ("com.apple.eloquence.en-US.Reed", "en-US"),
        ("com.apple.voice.compact.en-GB.Daniel", "en-GB"),
        ("com.apple.voice.super-compact.en-AU.Karen", "en-AU")
    ]
    let index = presets.indices.contains(Int(selection)) ? Int(selection) : 0
    let (identifier, language) = presets[index]
    message.voice = AVSpeechSynthesisVoice(identifier: identifier) ?? AVSpeechSynthesisVoice(language: language)
    message.rate = AVSpeechUtteranceDefaultSpeechRate * 0.97
    speaker.speak(message)
    return 1
}

import SwiftUI
import ScreenCaptureKit
import Speech
import AVFoundation

struct Failure: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Frame {
    let image: CGImage
    let jpeg: Data
    let window: CGWindowID
    let owner: String
    let pid: pid_t
    let display: CGDirectDisplayID
    let bounds: CGRect
    let time = Date()

    static func capture() async throws -> Frame {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw Failure("Allow Screen Recording for Nephlim in System Settings, then reopen it.")
        }
        let desktop = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = ProcessInfo.processInfo.processIdentifier
        guard let monitor = desktop.displays.first(where: {$0.displayID == CGMainDisplayID()}),
              let front = desktop.windows.first(where: {
                  $0.windowLayer == 0 && $0.owningApplication?.processID != me &&
                  $0.frame.intersects(monitor.frame) && $0.frame.width > 50 && $0.frame.height > 50
              }), let app = front.owningApplication else {
            throw Failure("Open the target window on the main display.")
        }
        let filter = SCContentFilter(display: monitor, excludingApplications: desktop.applications.filter{$0.processID == me}, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = min(1440, monitor.width)
        config.height = config.width * monitor.height / monitor.width
        config.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let bitmap = NSBitmapImageRep(cgImage: img)
        guard let bytes = bitmap.representation(using: .jpeg, properties: [.compressionFactor:0.86]) else {
            throw Failure("Could not encode screen.")
        }
        return Frame(image: img, jpeg: bytes, window: front.windowID, owner: app.applicationName, pid: app.processID, display: monitor.displayID, bounds: monitor.frame)
    }

    func patch(_ x: Double, _ y: Double) -> Data? {
        let rect = CGRect(x: axis(x,image.width)-42, y: axis(y,image.height)-32, width: 85, height: 65)
        guard let crop = image.cropping(to: rect.intersection(CGRect(x:0,y:0,width:image.width,height:image.height))) else {return nil}
        return NSBitmapImageRep(cgImage: crop).representation(using:.png,properties:[:])
    }
}

struct Action {
    let verb: String
    let x, y: Double
    let dy: Int32
    let risk: String
    init?(_ info: [String:String]) {
        guard let op = info["action"], ["move","click","scroll"].contains(op),
              let u = Int(info["x"] ?? ""), let v = Int(info["y"] ?? ""),
              (0...1000).contains(u), (0...1000).contains(v),
              let delta = Int32(info["dy"] ?? ""), (-6...6).contains(delta) else {return nil}
        verb = op; x = Double(u)/1000; y = Double(v)/1000; dy = delta; risk = info["risk"] ?? ""
    }
    var label: String { verb == "scroll" ? (dy > 0 ? "Scroll up" : "Scroll down") : verb.capitalized }
    @MainActor func perform(_ frame: Frame) async throws {
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary) else {
            throw Failure("Allow Nephlim in Accessibility, then capture again.")
        }
        let point = CGPoint(x:axis(x,Int(frame.bounds.width)),y:axis(y,Int(frame.bounds.height)))
        guard frame.bounds.contains(point), point.y > 25 else {throw Failure("Target is outside the workspace.")}
        let before = NSEvent.mouseLocation
        NSApp.hide(nil)
        defer { NSApp.unhide(nil); NSApp.activate(ignoringOtherApps:true) }
        try await Task.sleep(nanoseconds: 450_000_000)
        let current = try await Frame.capture()
        try Task.checkCancellation()
        guard Date().timeIntervalSince(frame.time) < 120, frame.display == current.display,
              frame.bounds == current.bounds, frame.window == current.window,
              frame.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              before == NSEvent.mouseLocation, let old = frame.patch(x,y), old == current.patch(x,y),
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String:Any]],
              let hit = windows.first(where: { row in
                  guard let raw = row[kCGWindowBounds as String] as? NSDictionary,
                        let rect = CGRect(dictionaryRepresentation:raw) else {return false}
                  return rect.contains(point) && (row[kCGWindowLayer as String] as? Int ?? -1) >= 0
              }), hit[kCGWindowNumber as String] as? UInt32 == frame.window else {
            throw Failure("Target changed or is outside the front window. Capture again.")
        }
        func mouse(_ type: CGEventType) {
            CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left)?.post(tap:.cghidEventTap)
        }
        mouse(.mouseMoved)
        if verb == "click" { mouse(.leftMouseDown); mouse(.leftMouseUp) }
        if verb == "scroll" {
            let event = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:dy,wheel2:0,wheel3:0)
            event?.location = point
            event?.post(tap:.cghidEventTap)
        }
        try await Task.sleep(nanoseconds:250_000_000)
    }
}

final class Voice {
    let speaker = AVSpeechSynthesizer()
    let engine = AVAudioEngine()
    var task: SFSpeechRecognitionTask?
    var request: SFSpeechAudioBufferRecognitionRequest?
    var tapped = false
    func stop() {
        speaker.stopSpeaking(at:.immediate)
        engine.stop()
        if tapped {engine.inputNode.removeTap(onBus:0); tapped = false}
        request?.endAudio(); request = nil
        task?.cancel(); task = nil
    }
    func listen(_ update: @escaping (String,Bool)->Void) async throws {
        // macOS kills (TCC abort) any process that requests speech/mic access
        // without usage-description keys in its Info.plist. The bare SwiftPM
        // binary has no bundle, so explain instead of crashing; the bundled
        // Nephlim.app (see bundle-app.sh) carries both keys.
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            throw Failure("Microphone dictation needs the bundled app: the bare dev binary has no privacy usage descriptions, so macOS would kill it. Run ./bundle-app.sh, then open Nephlim.app.")
        }
        let permission = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning:$0) }
        }
        guard permission == .authorized, await AVCaptureDevice.requestAccess(for:.audio) else {
            throw Failure("Allow Microphone and Speech Recognition in System Settings.")
        }
        guard let recognizer = SFSpeechRecognizer(locale:Locale(identifier:"en-US")), recognizer.supportsOnDeviceRecognition else {
            throw Failure("Enable English (US) dictation in Keyboard settings for offline speech.")
        }
        try Task.checkCancellation()
        let input = engine.inputNode
        let format = input.outputFormat(forBus:0)
        guard format.sampleRate > 0 && format.channelCount > 0 else {throw Failure("No active microphone.")}
        let stream = SFSpeechAudioBufferRecognitionRequest()
        stream.requiresOnDeviceRecognition = true
        stream.shouldReportPartialResults = true
        request = stream
        input.installTap(onBus:0,bufferSize:1024,format:format) {buffer,_ in stream.append(buffer)}
        tapped = true
        try engine.start()
        task = recognizer.recognitionTask(with:stream) { result,error in
            DispatchQueue.main.async {
                update(result?.bestTranscription.formattedString ?? "", error != nil || result?.isFinal == true)
            }
        }
    }
}

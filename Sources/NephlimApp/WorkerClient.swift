import Foundation

struct WorkerResponse: Decodable {
    let jsonrpc: String?
    let id: Int?
    let result: [String: String]?
    let error: WorkerError?
}

struct WorkerError: Decodable {
    let code: Int
    let message: String
}

enum WorkerClientError: LocalizedError {
    case notFound
    case launchFailed(String)
    case badResponse(String)
    case timeout(Int)
    case mismatchedID(sent: Int, got: Int?)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "Worker not found. Run from the project root, or build it with ./bundle-worker.sh."
        case .launchFailed(let msg):
            return "Worker launch failed: \(msg)"
        case .badResponse(let msg):
            return "Bad worker response: \(msg)"
        case .timeout(let seconds):
            return "Worker timed out after \(seconds)s. Nothing was sent again automatically."
        case .mismatchedID(let sent, let got):
            return "Worker response ID mismatch (sent \(sent), got \(got.map(String.init) ?? "none")). Response discarded."
        }
    }
}

/// One-shot NDJSON worker client: spawns the bundled worker (or the dev
/// `.venv` worker), writes a single newline-terminated JSON-RPC request,
/// closes stdin, reads one response line, verifies its ID. Supports
/// timeout (terminates the process) and cancellation via `cancelCurrent()`.
final class WorkerClient: @unchecked Sendable {
    static let shared = WorkerClient()

    /// The only models the UI may ever request. The worker re-validates
    /// against the live catalog (free pricing + vision + tools) regardless.
    static let allowedModels: [String] = [
        "nvidia/nemotron-3.5-super-vl:free",
        "google/gemma-4-31b-it:free",
        "google/gemma-4-26b-a4b-it:free"
    ]

    private let lock = NSLock()
    private var currentProcess: Process?
    private var nextID = 1

    private func allocateID() -> Int {
        lock.lock(); defer { lock.unlock() }
        let id = nextID
        nextID += 1
        return id
    }

    private func setCurrent(_ process: Process) {
        lock.lock(); currentProcess = process; lock.unlock()
    }

    private func clearCurrent(_ process: Process) {
        lock.lock()
        if currentProcess === process { currentProcess = nil }
        lock.unlock()
    }

    /// Terminate the in-flight worker process (used by Cancel / Emergency Stop).
    func cancelCurrent() {
        lock.lock()
        let process = currentProcess
        lock.unlock()
        if let process, process.isRunning { process.terminate() }
    }

    /// Locate the project root: env override, cwd or its ancestors, then
    /// ancestors of the executable (covers `swift run` from anywhere).
    static func projectRoot() -> URL {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["NEPHLIM_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        func hasMarker(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.appendingPathComponent("worker.py").path)
                || fm.fileExists(atPath: url.appendingPathComponent("dist/worker/worker").path)
        }
        var candidates: [URL] = []
        var cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        for _ in 0..<6 { candidates.append(cwd); cwd.deleteLastPathComponent() }
        if let exe = Bundle.main.executableURL {
            var dir = exe.deletingLastPathComponent()
            for _ in 0..<8 { candidates.append(dir); dir.deleteLastPathComponent() }
        }
        return candidates.first(where: hasMarker) ?? URL(fileURLWithPath: fm.currentDirectoryPath)
    }

    func send(prompt: String,
              frameBase64: String? = nil,
              historyJSON: String? = nil,
              preferredModel: String? = nil,
              timeoutSeconds: Int = 60) async throws -> WorkerResponse {
        let id = allocateID()
        return try await runOnce(id: id, prompt: prompt, frameBase64: frameBase64,
                                 historyJSON: historyJSON, preferredModel: preferredModel,
                                 timeoutSeconds: timeoutSeconds)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    private func runOnce(id: Int, prompt: String, frameBase64: String?,
                         historyJSON: String?, preferredModel: String?,
                         timeoutSeconds: Int) async throws -> WorkerResponse {
        let root = Self.projectRoot()
        let fm = FileManager.default
        let distWorker = root.appendingPathComponent("dist/worker/worker").path

        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let bundledWorker = Bundle.main.resourceURL?.appendingPathComponent("worker/worker").path
        if let bundledWorker, fm.fileExists(atPath: bundledWorker) {
            // Standalone bundle: PyInstaller worker copied into Resources/worker.
            process.executableURL = URL(fileURLWithPath: bundledWorker)
            process.currentDirectoryURL = Bundle.main.resourceURL ?? root
        } else if fm.fileExists(atPath: distWorker) {
            process.executableURL = URL(fileURLWithPath: distWorker)
            process.currentDirectoryURL = root
        } else {
            let py = root.appendingPathComponent(".venv/bin/python").path
            guard fm.fileExists(atPath: py) else { throw WorkerClientError.notFound }
            process.executableURL = URL(fileURLWithPath: py)
            process.arguments = ["-B", "worker.py"]
            process.currentDirectoryURL = root
            var env = ProcessInfo.processInfo.environment
            let freefallSrc = root.appendingPathComponent("upstream/freefall/src").path
            let existing = env["PYTHONPATH"] ?? ""
            env["PYTHONPATH"] = existing.isEmpty ? freefallSrc : "\(freefallSrc):\(existing)"
            process.environment = env
        }

        do {
            try process.run()
        } catch {
            throw WorkerClientError.launchFailed(error.localizedDescription)
        }
        setCurrent(process)
        defer { clearCurrent(process) }

        // Watchdog: terminate the process so the blocked read unblocks.
        let timedOut = Flag()
        let watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(1, timeoutSeconds)) * 1_000_000_000)
            guard !Task.isCancelled, process.isRunning else { return }
            timedOut.set()
            process.terminate()
            self?.clearCurrent(process)
        }
        defer { watchdog.cancel() }

        // Build request: prompt always; frame only when explicitly approved
        // in the UI; history only for text requests; model only if allowlisted.
        var params: [String: String] = ["prompt": prompt]
        if let frameBase64, !frameBase64.isEmpty { params["frame"] = frameBase64 }
        if let historyJSON, !historyJSON.isEmpty { params["history"] = historyJSON }
        if let preferredModel, Self.allowedModels.contains(preferredModel) {
            params["model"] = preferredModel
        }
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": "task.start",
            "params": params
        ]
        do {
            var line = try JSONSerialization.data(withJSONObject: request)
            line.append(contentsOf: [0x0A])
            try stdinPipe.fileHandleForWriting.write(contentsOf: line)
            try stdinPipe.fileHandleForWriting.close()
        } catch {
            if process.isRunning { process.terminate() }
            throw WorkerClientError.badResponse("could not write request: \(error.localizedDescription)")
        }

        // Read stdout/stderr off the calling thread until EOF (process exit).
        let emptied = await Task.detached(priority: .userInitiated) { [stdoutPipe, stderrPipe, process] in
            let out = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let err = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (out, err, process.terminationStatus)
        }.value
        let (outData, errData, status) = emptied

        if timedOut.get() { throw WorkerClientError.timeout(timeoutSeconds) }
        try Task.checkCancellation()

        guard let outStr = String(data: outData, encoding: .utf8),
              !outStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let errStr = String(data: errData, encoding: .utf8) ?? ""
            let trimmed = errStr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw WorkerClientError.badResponse(
                "empty stdout (exit \(status))\(trimmed.isEmpty ? "" : ". stderr: \(trimmed.prefix(500))")")
        }
        let trimmed = outStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let jsonData = trimmed.data(using: .utf8) else {
            throw WorkerClientError.badResponse("non-utf8 output")
        }
        let decoded: WorkerResponse
        do {
            decoded = try JSONDecoder().decode(WorkerResponse.self, from: jsonData)
        } catch {
            throw WorkerClientError.badResponse("undecodable output: \(error.localizedDescription)")
        }
        guard decoded.id == id else {
            throw WorkerClientError.mismatchedID(sent: id, got: decoded.id)
        }
        guard decoded.result != nil || decoded.error != nil else {
            throw WorkerClientError.badResponse("response had neither result nor error")
        }
        return decoded
    }
}

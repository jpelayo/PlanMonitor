import Foundation

/// What one run gave, and when the script says its figures were read (`nil`: an older script, or a
/// run that never got that far).
nonisolated struct AlibabaScriptRun: Sendable {
    var result: Result<Data, AlibabaRunError>
    var readAt: Date?
}

/// Runs the helper script and returns what it printed. A protocol so tests and the isolated test
/// host never run anything on the machine.
nonisolated protocol AlibabaScriptRunning: Sendable {
    func scriptState() -> AlibabaScriptState
    func run(timeout: TimeInterval) async -> AlibabaScriptRun
}

/// Under the test host and UI tests: nothing is installed, nothing is ever run.
nonisolated struct NullAlibabaScriptRunner: AlibabaScriptRunning {
    func scriptState() -> AlibabaScriptState { .notInstalled }
    func run(timeout: TimeInterval) async -> AlibabaScriptRun { AlibabaScriptRun(result: .failure(.scriptMissing)) }
}

/// The real runner: `NSUserUnixTask` on the script in the app's Application Scripts folder — the
/// only way a sandboxed app may run something outside the sandbox, and only what the user put there.
/// `UserUnixTaskGoogleAIRunner`, copied: one module is one namespace.
nonisolated struct UserUnixTaskAlibabaRunner: AlibabaScriptRunning {
    /// Output beyond this is dropped; the usage reply is under 1 KB.
    static let outputCap = 1 << 20

    static var scriptsDirectory: URL? {
        try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    static var scriptURL: URL? {
        scriptsDirectory?.appendingPathComponent(AlibabaScript.fileName)
    }

    func scriptState() -> AlibabaScriptState {
        guard let url = Self.scriptURL,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .notInstalled }
        return AlibabaScript.state(forInstalledText: String(decoding: data.prefix(4096), as: UTF8.self))
    }

    func run(timeout: TimeInterval) async -> AlibabaScriptRun {
        guard let url = Self.scriptURL, FileManager.default.fileExists(atPath: url.path) else {
            return AlibabaScriptRun(result: .failure(.scriptMissing))
        }
        let task: NSUserUnixTask
        do {
            task = try NSUserUnixTask(url: url)
        } catch {
            return AlibabaScriptRun(result: .failure(.launchFailed))
        }

        let output = Pipe()
        let errors = Pipe()
        let stdoutBuffer = AlibabaCappedBuffer(cap: Self.outputCap)
        let stderrBuffer = AlibabaCappedBuffer(cap: 16 * 1024)
        output.fileHandleForReading.readabilityHandler = { stdoutBuffer.append($0.availableData) }
        errors.fileHandleForReading.readabilityHandler = { stderrBuffer.append($0.availableData) }
        task.standardOutput = output.fileHandleForWriting
        task.standardError = errors.fileHandleForWriting

        let gate = AlibabaOnceGate()
        return await withCheckedContinuation { continuation in
            task.execute(withArguments: nil) { error in
                // The child has exited: drain what is still in the pipes, then decide.
                for (pipe, buffer) in [(output, stdoutBuffer), (errors, stderrBuffer)] {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    try? pipe.fileHandleForWriting.close()
                    buffer.append(pipe.fileHandleForReading.readDataToEndOfFile())
                }
                guard gate.claim() else { return }
                let stderr = stderrBuffer.data
                continuation.resume(returning: AlibabaScriptRun(
                    result: Self.classify(error: error, stdout: stdoutBuffer.data, stderr: stderr),
                    readAt: AlibabaScript.readAt(inErrorOutput: stderr)
                ))
            }
            // NSUserUnixTask cannot be cancelled: on timeout the result is abandoned.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard gate.claim() else { return }
                continuation.resume(returning: AlibabaScriptRun(result: .failure(.timedOut)))
            }
        }
    }

    /// A clean exit hands stdout to the parser. Otherwise: a usage reply on stdout still wins; then
    /// the not-found markers; then bl's error object or exit status 3 (no sign-in); then the kind of
    /// failure. stderr is only matched against the markers and stdout only read for `error.code` —
    /// neither is kept.
    static func classify(error: (any Error)?, stdout: Data, stderr: Data) -> Result<Data, AlibabaRunError> {
        if error == nil { return .success(stdout) }
        do {
            _ = try AlibabaUsageReport.parse(stdout)
            return .success(stdout)
        } catch .notSignedIn {
            return .failure(.notSignedIn)
        } catch {
            // Not a reply: fall through to the markers and the exit status.
        }
        let text = String(decoding: stderr, as: UTF8.self)
        if text.contains(AlibabaScript.blNotFoundMarker) { return .failure(.blNotFound) }
        if text.contains(AlibabaScript.nodeNotFoundMarker) { return .failure(.nodeNotFound) }
        let nsError = error! as NSError
        if nsError.domain == NSPOSIXErrorDomain || nsError.domain == "NSUserScriptTaskErrorDomain" {
            let exit = Int32(truncatingIfNeeded: nsError.code)
            if exit == Int32(AlibabaUsageReport.notSignedInCode) { return .failure(.notSignedIn) }
            return .failure(.blFailed(exit: exit))
        }
        return .failure(.launchFailed)
    }
}

/// Collects pipe output from the readability handler's queue, up to a cap.
private nonisolated final class AlibabaCappedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    private let cap: Int

    init(cap: Int) { self.cap = cap }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        let room = cap - storage.count
        guard room > 0 else { return }
        storage.append(chunk.prefix(room))
    }

    var data: Data {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

/// Lets exactly one of the completion and the timeout resume the continuation.
private nonisolated final class AlibabaOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

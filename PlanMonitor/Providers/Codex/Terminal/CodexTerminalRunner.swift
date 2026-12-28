import Foundation

/// What one run gave, and when the script says its figures were read (`nil`: an older script, or a
/// run that never got that far).
nonisolated struct CodexTerminalRun: Sendable {
    var result: Result<Data, CodexTerminalError>
    var readAt: Date?
}

/// Runs the terminal helper script and returns what it printed. A protocol so tests and the
/// isolated test host never run anything on the machine.
nonisolated protocol CodexTerminalRunning: Sendable {
    func scriptState() -> CodexTerminalScriptState
    func run(timeout: TimeInterval) async -> CodexTerminalRun
}

/// Under the test host and UI tests: nothing is installed, nothing is ever run.
nonisolated struct NullCodexTerminalRunner: CodexTerminalRunning {
    func scriptState() -> CodexTerminalScriptState { .notInstalled }
    func run(timeout: TimeInterval) async -> CodexTerminalRun { CodexTerminalRun(result: .failure(.scriptMissing)) }
}

/// The real runner: `NSUserUnixTask` on the script in the app's Application Scripts folder.
/// `UserUnixTaskGoogleAIRunner`, copied: one module is one namespace.
nonisolated struct UserUnixTaskCodexTerminalRunner: CodexTerminalRunning {
    /// Output beyond this is dropped; the reply is about 2 KB.
    static let outputCap = 1 << 20

    static var scriptsDirectory: URL? {
        try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    static var scriptURL: URL? {
        scriptsDirectory?.appendingPathComponent(CodexTerminalScript.fileName)
    }

    func scriptState() -> CodexTerminalScriptState {
        guard let url = Self.scriptURL,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .notInstalled }
        return CodexTerminalScript.state(forInstalledText: String(decoding: data.prefix(4096), as: UTF8.self))
    }

    func run(timeout: TimeInterval) async -> CodexTerminalRun {
        guard let url = Self.scriptURL, FileManager.default.fileExists(atPath: url.path) else {
            return CodexTerminalRun(result: .failure(.scriptMissing))
        }
        let task: NSUserUnixTask
        do {
            task = try NSUserUnixTask(url: url)
        } catch {
            return CodexTerminalRun(result: .failure(.launchFailed))
        }

        let output = Pipe()
        let errors = Pipe()
        let stdoutBuffer = CodexTerminalCappedBuffer(cap: Self.outputCap)
        let stderrBuffer = CodexTerminalCappedBuffer(cap: 16 * 1024)
        output.fileHandleForReading.readabilityHandler = { stdoutBuffer.append($0.availableData) }
        errors.fileHandleForReading.readabilityHandler = { stderrBuffer.append($0.availableData) }
        task.standardOutput = output.fileHandleForWriting
        task.standardError = errors.fileHandleForWriting

        let gate = CodexTerminalOnceGate()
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
                continuation.resume(returning: CodexTerminalRun(
                    result: Self.classify(error: error, stdout: stdoutBuffer.data, stderr: stderr),
                    readAt: CodexTerminalScript.readAt(inErrorOutput: stderr)
                ))
            }
            // NSUserUnixTask cannot be cancelled: on timeout the result is abandoned.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard gate.claim() else { return }
                continuation.resume(returning: CodexTerminalRun(result: .failure(.timedOut)))
            }
        }
    }

    /// A clean exit hands stdout to the parser. Otherwise a readable reply still wins; then the
    /// not-found marker; then the exit status. stderr is only matched against the marker, never kept.
    static func classify(error: (any Error)?, stdout: Data, stderr: Data) -> Result<Data, CodexTerminalError> {
        if error == nil { return .success(stdout) }
        if (try? CodexTerminalReport.parse(stdout)) != nil { return .success(stdout) }
        let text = String(decoding: stderr, as: UTF8.self)
        if text.contains(CodexTerminalScript.codexNotFoundMarker) { return .failure(.codexNotFound) }
        if text.contains(CodexTerminalScript.codexCannotStartMarker) { return .failure(.codexCannotStart) }
        let nsError = error! as NSError
        if nsError.domain == NSPOSIXErrorDomain || nsError.domain == "NSUserScriptTaskErrorDomain" {
            return .failure(.codexFailed(exit: Int32(truncatingIfNeeded: nsError.code)))
        }
        return .failure(.launchFailed)
    }
}

/// Collects pipe output from the readability handler's queue, up to a cap.
private nonisolated final class CodexTerminalCappedBuffer: @unchecked Sendable {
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
private nonisolated final class CodexTerminalOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

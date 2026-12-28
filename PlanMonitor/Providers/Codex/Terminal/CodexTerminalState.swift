import Foundation

/// Whether Codex's terminal helper script is in the app's Application Scripts folder, and which
/// version. `GoogleAIScriptState`, copied: one module is one namespace.
nonisolated enum CodexTerminalScriptState: Equatable, Sendable {
    case notInstalled
    /// Installed, but an older version than this build writes.
    case outdated(found: Int)
    case installed
}

/// Why a terminal run produced no figures. Only the kind is kept: codex's output is never shown
/// or logged.
nonisolated enum CodexTerminalError: Error, Equatable, Sendable {
    /// The script is not installed: nothing was run.
    case scriptMissing
    /// The script found no `codex` executable (exit 127 with its marker).
    case codexNotFound
    /// The script found `codex`, but the system could not start it (exit 126 with its marker).
    case codexCannotStart
    /// codex answered the limits request with an error about signing in.
    case notSignedIn
    /// codex ran and failed for another reason.
    case codexFailed(exit: Int32)
    /// codex answered with something this build cannot read.
    case reportChanged
    /// No answer within the time limit.
    case timedOut
    /// macOS refused to run the script.
    case launchFailed

    /// Worth retrying on the next cycle. The setup states are not: they need the user.
    var isTransient: Bool {
        switch self {
        case .scriptMissing, .codexNotFound, .codexCannotStart, .notSignedIn: false
        case .codexFailed, .reportChanged, .timedOut, .launchFailed: true
        }
    }

    var needsSetup: Bool { !isTransient }

    var message: String {
        switch self {
        case .scriptMissing:
            String(localized: "The helper script is not installed.")
        case .codexNotFound:
            String(localized: "The codex command was not found. Install the Codex CLI.")
        case .codexCannotStart:
            String(localized: "codex is installed but can't start on this Mac. Reinstall it with OpenAI's installer.")
        case .notSignedIn:
            String(localized: "codex is not signed in. Run codex in Terminal and sign in.")
        case .codexFailed:
            String(localized: "codex could not read your limits.")
        case .reportChanged:
            String(localized: "codex's reply has changed. Update PlanMonitor.")
        case .timedOut:
            String(localized: "codex did not answer in time.")
        case .launchFailed:
            String(localized: "macOS could not run the helper script.")
        }
    }
}

/// Which route supplied the figures on show.
nonisolated enum CodexUsageSource: String, Equatable, Sendable {
    case web
    case terminal
}

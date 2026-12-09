import Foundation

/// Whether the helper script is in the app's Application Scripts folder, and which version.
nonisolated enum AlibabaScriptState: Equatable, Sendable {
    case notInstalled
    /// Installed, but an older version than this build writes.
    case outdated(found: Int)
    case installed
}

/// Why a run produced no figures. Only the kind is kept: bl's output is never shown or logged.
nonisolated enum AlibabaRunError: Error, Equatable, Sendable {
    /// The script is not installed: nothing was run.
    case scriptMissing
    /// The script found no `bl` executable (exit 127 with its marker).
    case blNotFound
    /// `bl` was found but no `node` to run it (exit 126 with its marker).
    case nodeNotFound
    /// bl has no sign-in (its error code 3, or the gateway's `NotLogined`).
    case notSignedIn
    /// Signed in, but the account has no Token Plan.
    case noPlan
    /// bl ran and failed for another reason.
    case blFailed(exit: Int32)
    /// bl answered with something this build cannot read.
    case reportChanged
    /// No answer within the time limit.
    case timedOut
    /// macOS refused to run the script.
    case launchFailed

    /// Worth retrying on the next cycle with the figures kept. The setup states are not: they
    /// need the user, and show no gauges (combo-app §5: an expired sign-in is shown signed out).
    var isTransient: Bool {
        switch self {
        case .scriptMissing, .blNotFound, .nodeNotFound, .notSignedIn, .noPlan: false
        case .blFailed, .reportChanged, .timedOut, .launchFailed: true
        }
    }

    /// Needs the user rather than a retry.
    var needsSetup: Bool { !isTransient }

    var message: String {
        switch self {
        case .scriptMissing:
            String(localized: "The helper script is not installed.")
        case .blNotFound:
            String(localized: "The bl command was not found. Install Model Studio's CLI: npm install -g bailian-cli")
        case .nodeNotFound:
            String(localized: "Node.js was not found. bl needs it.")
        case .notSignedIn:
            String(localized: "bl is not signed in. In Terminal, run: bl auth login --oauth")
        case .noPlan:
            String(localized: "No Token Plan on this account.")
        case .blFailed:
            String(localized: "bl could not read your usage.")
        case .reportChanged:
            String(localized: "bl's usage reply has changed. Update PlanMonitor.")
        case .timedOut:
            String(localized: "bl did not answer in time.")
        case .launchFailed:
            String(localized: "macOS could not run the helper script.")
        }
    }
}

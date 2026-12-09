import AppKit
import Foundation

/// Puts the terminal helper script where `NSUserUnixTask` may run it, through a Save dialog that
/// opens in the app's Application Scripts folder (the `files.user-selected.read-write` entitlement).
/// Saving anywhere else is refused. `GoogleAIScriptInstaller`, copied: one module is one namespace.
@MainActor
enum CodexTerminalInstaller {
    enum Outcome: Equatable {
        case installed
        case cancelled
        case wrongFolder
        case failed(String)
    }

    static func install() -> Outcome {
        guard let directory = UserUnixTaskCodexTerminalRunner.scriptsDirectory else {
            return .failed(String(localized: "The scripts folder could not be found."))
        }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.directoryURL = directory
        panel.nameFieldStringValue = CodexTerminalScript.fileName
        panel.canCreateDirectories = false
        panel.isExtensionHidden = false
        panel.title = String(localized: "Install script")
        panel.message = String(localized: "Click Install to add PlanMonitor's helper here.")
        panel.prompt = String(localized: "Install")
        guard panel.runModal() == .OK, let url = panel.url else { return .cancelled }

        guard url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              url.lastPathComponent == CodexTerminalScript.fileName else {
            return .wrongFolder
        }
        do {
            try Data(CodexTerminalScript.contents.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        } catch {
            return .failed(error.localizedDescription)
        }
        return .installed
    }

    /// Opens the folder in Finder, the script selected when it is there.
    static func showFolder() {
        guard let directory = UserUnixTaskCodexTerminalRunner.scriptsDirectory else { return }
        if let script = UserUnixTaskCodexTerminalRunner.scriptURL, FileManager.default.fileExists(atPath: script.path) {
            NSWorkspace.shared.activateFileViewerSelecting([script])
        } else {
            NSWorkspace.shared.open(directory)
        }
    }
}

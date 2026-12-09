import AppKit
import SwiftUI

/// "Get Codex usage by terminal": one sentence, the result line, and two buttons — Test now and
/// Install. `GoogleAISetupView`'s layout: Install opens the Save dialog already in the right folder
/// and tests right after; the result line says what is missing (codex, its sign-in), if anything.
struct CodexTerminalSetupView: View {
    @Bindable var viewModel: CodexUsageViewModel
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Get Codex usage by terminal").font(.title2.bold())

            Text("PlanMonitor reads your Codex limits through the Codex command-line tool you're signed in to. Install adds a small helper so it can.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Text(viewModel.terminalSetupMessage ?? scriptStateText)
                .font(.caption)
                .foregroundStyle(viewModel.terminalSetupMessage != nil && viewModel.terminalError != nil ? Color.red : Color.secondary)
                // Three lines reserved: the window is sized once (WindowRouter, crash 2026-12-07).
                .lineLimit(3, reservesSpace: true)

            HStack {
                Button(String(localized: "Close")) { WindowRouter.shared.close(.setupCodexTerminal) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(String(localized: "Test now")) {
                    Task { isWorking = true; await viewModel.testTerminal(); isWorking = false }
                }
                .disabled(viewModel.terminalScriptState == .notInstalled || isWorking)
                Button(installTitle) {
                    Task { isWorking = true; await viewModel.installTerminalScript(); isWorking = false }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            viewModel.refreshTerminalScriptState()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private var installTitle: String {
        viewModel.terminalScriptState == .notInstalled
            ? String(localized: "Install script…")
            : String(localized: "Reinstall script…")
    }

    private var scriptStateText: String {
        switch viewModel.terminalScriptState {
        case .installed: String(localized: "Installed")
        case .outdated: String(localized: "Outdated")
        case .notInstalled: String(localized: "Not installed")
        }
    }
}

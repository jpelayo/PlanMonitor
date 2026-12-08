import AppKit
import SwiftUI

struct MiniMaxConnectKeyView: View {
    @Bindable var viewModel: MiniMaxViewModel
    @Environment(\.openURL) private var openURL
    @State private var key = ""

    /// A key's shape, not a sentence: shown as typed, never translated.
    private let placeholder = "sk-cp-…"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect MiniMax").font(.title2.bold())

            Text("PlanMonitor needs your MiniMax **Token Plan key** to read your 5-hour and weekly limits. It only reads them and never calls a model.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. In the MiniMax console, open Account → Token Plan")
                Text("2. Copy the Token Plan API key")
                Text("3. Paste it below")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text("A pay-as-you-go API key does not work: it has no Token Plan.")
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            Button(String(localized: "Open the MiniMax console")) {
                openURL(URL(string: "https://platform.minimax.io")!)
            }
            .buttonStyle(.link)
            .font(.caption)

            SecureField(placeholder, text: $key)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await connect() } }

            // Always present, three lines reserved: the window is sized once and never follows
            // its content (WindowRouter, crash 2026-12-07), so an error must not change the height.
            Text(verbatim: viewModel.connectError ?? "")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(3, reservesSpace: true)

            Text("The key is stored in your local Keychain. Requests go directly to MiniMax.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button(String(localized: "Cancel")) { WindowRouter.shared.close(.connectMiniMax) }
                Button(String(localized: "Connect")) { Task { await connect() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(key.isEmpty || viewModel.isLoading)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }

    private func connect() async {
        guard !key.isEmpty else { return }
        if await viewModel.connect(with: key) {
            key = ""
            WindowRouter.shared.close(.connectMiniMax)
        }
    }
}

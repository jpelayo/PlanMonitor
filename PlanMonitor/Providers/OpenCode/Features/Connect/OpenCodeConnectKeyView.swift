import AppKit
import SwiftUI

struct OpenCodeConnectKeyView: View {
    @Bindable var viewModel: OpenCodeViewModel
    @Environment(\.openURL) private var openURL
    @State private var key = ""

    /// A key's shape, not a sentence: shown as typed, never translated.
    private let placeholder = "oc_sk_…"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect OpenCode").font(.title2.bold())

            Text("PlanMonitor needs an OpenCode Console API key that can **read your Go limits and credit balance**. It cannot call models or spend credit.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. In the OpenCode Console, open Settings → Account → Personal API keys → Add")
                Text("2. Give the key wide read permissions")
                Text("3. Paste it below")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            // User request 2026-12-07: probed that day, only a personal key reads billing —
            // service-account keys (Credentials) answer 403 even with Full access.
            Text("Only a personal key created there works: keys created anywhere else, such as the workspace's Credentials, do not.")
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            Button(String(localized: "Open the OpenCode Console")) {
                openURL(URL(string: "https://opencode.ai/console")!)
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

            Text("The key is stored in your local Keychain. Requests go directly to OpenCode.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button(String(localized: "Cancel")) { WindowRouter.shared.close(.connectOpenCode) }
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
            WindowRouter.shared.close(.connectOpenCode)
        }
    }
}

import AppKit
import SwiftUI

/// Settings › Service (user request 2026-12-08): the listening address, the RPC and MCP servers
/// (switch, port, status) and the access token. Rows keep a constant height — status lines reserve
/// their two lines — so nothing here resizes the Settings window (handoff §7m).
struct ServiceSettingsSection: View {
    @Bindable var service: ServiceController
    @Bindable var preferences: ServicePreferences

    init(service: ServiceController) {
        self.service = service
        self.preferences = service.preferences
    }

    var body: some View {
        Section(String(localized: "Service")) {
            VStack(alignment: .leading, spacing: 2) {
                Picker(String(localized: "Listening address"), selection: $preferences.listenAddress) {
                    ForEach(ServiceAddresses.choices, id: \.id) { choice in
                        Text(verbatim: label(for: choice)).tag(choice.id)
                    }
                }
                .pickerStyle(.menu)
                if let warning = addressWarning {
                    Text(warning)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2, reservesSpace: true)
                }
            }

            serverRow(.rpc, title: String(localized: "HTTP server (JSON)"), isOn: $preferences.rpcEnabled)
            serverRow(.mcp, title: String(localized: "MCP server"), isOn: $preferences.mcpEnabled)

            if preferences.anyEnabled {
                tokenRow
            }
        }
        .onAppear { service.refreshInterfaces() }
    }

    // MARK: Address

    /// Networks, not this Mac's addresses (user request 2026-12-08): the choice survives any change
    /// of Wi-Fi or DHCP lease.
    private func label(for choice: ServiceAddresses.Choice) -> String {
        let suffix: String
        switch choice.kind {
        case .loopback: suffix = String(localized: "this Mac only")
        case .lan: suffix = String(localized: "local network")
        case .privateNetwork: suffix = String(localized: "private network")
        case .tailscaleOrCGNAT: suffix = String(localized: "Tailscale or carrier-grade NAT")
        case .all: suffix = String(localized: "all addresses")
        }
        return "\(choice.id) (\(suffix))"
    }

    private var addressWarning: String? {
        let id = preferences.listenAddress
        guard id != ServiceAddresses.loopback else { return nil }
        if id == ServiceAddresses.tailscale, ServiceAddresses.hasTailscaleAddress(service.interfaces) {
            return String(localized: "Reachable from your Tailscale devices.")
        }
        return String(localized: "Reachable from other devices. Traffic is not encrypted: the token and figures can be read on this network.")
    }

    // MARK: Servers

    private func serverRow(_ endpoint: ServiceEndpoint, title: String, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(title, isOn: isOn)
                    .toggleStyle(.switch)
                Spacer()
                ServicePortField(preferences: preferences, endpoint: endpoint)
            }
            statusLine(service.status(for: endpoint))
        }
    }

    @ViewBuilder
    private func statusLine(_ status: ServiceController.Status) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch status {
            case .listening(let urls):
                Text(verbatim: urls.joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(2, reservesSpace: true)
                Spacer()
                Button(String(localized: "Copy")) { copy(urls.first ?? "") }
                    .controlSize(.small)
            default:
                Text(statusText(status))
                    .font(.caption2)
                    .foregroundStyle(statusIsProblem(status) ? Color.red : Color.secondary)
                    .lineLimit(2, reservesSpace: true)
                Spacer()
            }
        }
    }

    private func statusText(_ status: ServiceController.Status) -> String {
        switch status {
        case .off: String(localized: "Off")
        case .starting: String(localized: "Starting…")
        case .listening: ""
        case .failed(.portInUse): String(localized: "Another app is using this port")
        case .failed(.permissionDenied): String(localized: "macOS did not allow this port")
        case .failed: String(localized: "The server could not start")
        case .keychainUnavailable: String(localized: "The access token could not be read from the Keychain. Retrying.")
        }
    }

    private func statusIsProblem(_ status: ServiceController.Status) -> Bool {
        switch status {
        case .failed, .keychainUnavailable: true
        default: false
        }
    }

    // MARK: Token

    private var tokenRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(String(localized: "Access token"))
                Spacer()
                Text(verbatim: maskedToken)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Button(String(localized: "Copy")) { copy(service.token ?? "") }
                    .controlSize(.small)
                    .disabled(service.token == nil)
                Button(String(localized: "Regenerate")) {
                    Task { await service.regenerateToken() }
                }
                .controlSize(.small)
            }
            Text(service.tokenFailed
                 ? String(localized: "The Keychain did not save the token. The current token still works.")
                 : String(localized: "Clients send it as Authorization: Bearer <token>. Regenerating disconnects them."))
                .font(.caption2)
                .foregroundStyle(service.tokenFailed ? Color.red : Color.secondary)
                .lineLimit(2, reservesSpace: true)
        }
    }

    /// Never the whole token on screen: four dots and its last four characters.
    private var maskedToken: String {
        guard let token = service.token, token.count > 4 else { return "••••" }
        return "••••" + token.suffix(4)
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A port entry: digits only. Applied by itself a moment after typing stops (user report 2026-12-08:
/// a typed port that waited for Return looked applied but was not), and on Return, focus loss or when
/// Settings closes. An invalid entry turns red while typing and is reverted on Return, focus loss or close.
private struct ServicePortField: View {
    let preferences: ServicePreferences
    let endpoint: ServiceEndpoint
    @State private var text = ""
    @State private var refused = false
    @State private var pending: Task<Void, Never>?
    @FocusState private var focused: Bool

    static let settleDelay: Duration = .milliseconds(800)

    var body: some View {
        TextField(String(localized: "Port"), text: $text)
            .labelsHidden()
            .frame(width: 64)
            .multilineTextAlignment(.trailing)
            .font(.body.monospacedDigit())
            .foregroundStyle(refused ? Color.red : Color.primary)
            .focused($focused)
            .help(refused ? String(localized: "Use a port from 1024 to 65535, different for each server") : "")
            .onAppear { text = String(preferences.port(for: endpoint)) }
            .onChange(of: text) { _, new in
                let digits = new.filter(\.isNumber)
                if digits != new { text = digits; return }
                refused = false
                scheduleSettle()
            }
            .onSubmit { commit(revertIfInvalid: true) }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit(revertIfInvalid: true) } }
            .onDisappear { commit(revertIfInvalid: true) }
    }

    /// Applies the entry once typing pauses; an invalid one only turns red, so typing can go on.
    private func scheduleSettle() {
        pending?.cancel()
        guard text != String(preferences.port(for: endpoint)) else { pending = nil; return }
        pending = Task {
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            commit(revertIfInvalid: false)
        }
    }

    private func commit(revertIfInvalid: Bool) {
        pending?.cancel()
        pending = nil
        let current = String(preferences.port(for: endpoint))
        guard text != current else { refused = false; return }
        if let value = Int(text), preferences.setPort(value, for: endpoint) {
            refused = false
            return
        }
        refused = true
        if revertIfInvalid { text = current }
    }
}

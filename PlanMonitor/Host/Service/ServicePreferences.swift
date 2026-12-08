import Foundation
import Observation

/// The Service's settings (plan §2). Written to defaults only once chosen, like `groupedMenu.*`;
/// the token is never here — it lives in the Keychain (`ServiceTokenStore`).
@Observable
final class ServicePreferences {
    enum Keys {
        static let listenAddress = "service.listenAddress"
        static let rpcEnabled = "service.rpcEnabled"
        static let mcpEnabled = "service.mcpEnabled"
        static let rpcPort = "service.rpcPort"
        static let mcpPort = "service.mcpPort"
    }

    static let defaultRPCPort = 47820
    static let defaultMCPPort = 47821
    static let portRange = 1024...65535

    var listenAddress: String {
        didSet { persist(listenAddress, Keys.listenAddress, changed: listenAddress != oldValue) }
    }
    var rpcEnabled: Bool {
        didSet { persist(rpcEnabled, Keys.rpcEnabled, changed: rpcEnabled != oldValue) }
    }
    var mcpEnabled: Bool {
        didSet { persist(mcpEnabled, Keys.mcpEnabled, changed: mcpEnabled != oldValue) }
    }
    private(set) var rpcPort: Int
    private(set) var mcpPort: Int

    /// Called after any real change; the controller re-applies.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        // Read as a network id; an address stored by an earlier build maps to its network in memory
        // and is rewritten only when the user picks again.
        listenAddress = ServiceAddresses.normalized(defaults.string(forKey: Keys.listenAddress) ?? ServiceAddresses.loopback)
        rpcEnabled = defaults.object(forKey: Keys.rpcEnabled) as? Bool ?? false
        mcpEnabled = defaults.object(forKey: Keys.mcpEnabled) as? Bool ?? false
        let storedRPC = defaults.object(forKey: Keys.rpcPort) as? Int ?? Self.defaultRPCPort
        let storedMCP = defaults.object(forKey: Keys.mcpPort) as? Int ?? Self.defaultMCPPort
        let rpc = Self.portRange.contains(storedRPC) ? storedRPC : Self.defaultRPCPort
        rpcPort = rpc
        mcpPort = Self.portRange.contains(storedMCP) && storedMCP != rpc ? storedMCP
            : (rpc == Self.defaultMCPPort ? Self.defaultRPCPort : Self.defaultMCPPort)
    }

    var anyEnabled: Bool { rpcEnabled || mcpEnabled }

    func port(for endpoint: ServiceEndpoint) -> Int {
        endpoint == .rpc ? rpcPort : mcpPort
    }

    func isEnabled(_ endpoint: ServiceEndpoint) -> Bool {
        endpoint == .rpc ? rpcEnabled : mcpEnabled
    }

    /// Why a port entry is refused, or `nil` when it is fine.
    func portProblem(_ value: Int, for endpoint: ServiceEndpoint) -> PortProblem? {
        guard Self.portRange.contains(value) else { return .outOfRange }
        let other = endpoint == .rpc ? mcpPort : rpcPort
        return value == other ? .duplicate : nil
    }

    enum PortProblem: Equatable {
        case outOfRange
        case duplicate
    }

    /// Sets a port only if it is valid; an invalid entry is refused, never stored.
    @discardableResult
    func setPort(_ value: Int, for endpoint: ServiceEndpoint) -> Bool {
        guard portProblem(value, for: endpoint) == nil else { return false }
        switch endpoint {
        case .rpc:
            guard value != rpcPort else { return true }
            rpcPort = value
            persist(value, Keys.rpcPort, changed: true)
        case .mcp:
            guard value != mcpPort else { return true }
            mcpPort = value
            persist(value, Keys.mcpPort, changed: true)
        }
        return true
    }

    private func persist(_ value: Any, _ key: String, changed: Bool) {
        guard changed else { return }
        defaults.set(value, forKey: key)
        onChange?()
    }
}

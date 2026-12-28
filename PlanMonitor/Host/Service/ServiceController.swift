import Foundation
import Network
import Observation

/// Starts, restarts and stops the two listeners from `ServicePreferences` (plan §3). The only
/// owner of listeners; built by the composition root, started at launch (after the test-host guard,
/// before the demo return), stopped at quit.
///
/// - A listener restarts only when its own network choice, port or switch changed. A new token never
///   restarts one: both routers read it from `tokenBox` (2026-12-08 — a restart raced the old listener
///   for its port and showed "Another app is using this port").
/// - A new listener on a port an old one held starts only once that old one has released it.
/// - Each listener gets a generation number; a callback from a superseded one is ignored.
/// - The choice is a network (`ServiceAddresses`), never one of this Mac's addresses, so nothing waits
///   for an address; a path monitor only refreshes the URLs shown.
/// - Listeners start only once the token is stored; a Keychain failure starts nothing and retries.
/// - `canListen == false` (test host, UI tests) makes the whole thing inert.
@Observable
final class ServiceController {
    enum Status: Equatable {
        case off
        case starting
        /// Client URLs, one per concrete address.
        case listening([String])
        case failed(ServiceListenerFailure)
        /// The token could not be read or stored.
        case keychainUnavailable
    }

    private(set) var rpcStatus: Status = .off
    private(set) var mcpStatus: Status = .off
    private(set) var token: String?
    private(set) var tokenFailed = false
    /// This Mac's interfaces, for the URLs and the Tailscale hint only.
    private(set) var interfaces: [ServiceAddresses.Interface] = []

    @ObservationIgnored let preferences: ServicePreferences
    @ObservationIgnored private let tokenStore: ServiceTokenStore
    @ObservationIgnored private let appVersion: String
    @ObservationIgnored private let source: ServiceDataBox
    @ObservationIgnored private let canListen: Bool
    @ObservationIgnored private let interfaceProvider: () -> [ServiceAddresses.Interface]
    @ObservationIgnored private let tokenBox = ServiceTokenBox("")

    private struct Config: Equatable {
        var network: String
        var port: Int
    }

    private struct Running {
        var config: Config
        var listener: ServiceListener
        var generation: Int
    }

    private struct Release {
        var id: Int
        var task: Task<Void, Never>
    }

    @ObservationIgnored private var running: [ServiceEndpoint: Running] = [:]
    /// Ports whose old listener is still letting go, by port.
    @ObservationIgnored private var releasing: [Int: Release] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tokenTask: Task<Void, Never>?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?

    static let tokenRetryDelay: Duration = .seconds(30)

    init(
        preferences: ServicePreferences,
        tokenStore: ServiceTokenStore,
        appVersion: String,
        canListen: Bool,
        interfaceProvider: @escaping () -> [ServiceAddresses.Interface] = ServiceAddresses.interfaces,
        refresh: ServiceRefreshAction? = nil,
        data: @escaping ServiceDataSource
    ) {
        self.preferences = preferences
        self.tokenStore = tokenStore
        self.appVersion = appVersion
        self.canListen = canListen
        self.interfaceProvider = interfaceProvider
        self.source = ServiceDataBox(fetch: data, refresh: refresh)
        preferences.onChange = { [weak self] in self?.apply() }
    }

    func status(for endpoint: ServiceEndpoint) -> Status {
        endpoint == .rpc ? rpcStatus : mcpStatus
    }

    // MARK: Lifecycle

    func start() {
        guard canListen, !started else { return }
        started = true
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.apply() }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        apply()
    }

    /// Cancels both listeners and every open connection. Called from `applicationShouldTerminate`.
    func stop() {
        started = false
        pathMonitor?.cancel()
        pathMonitor = nil
        tokenTask?.cancel()
        tokenTask = nil
        for endpoint in Array(running.keys) { stopListener(endpoint) }
        setStatus(.off, for: .rpc)
        setStatus(.off, for: .mcp)
    }

    func refreshInterfaces() {
        interfaces = interfaceProvider()
    }

    // MARK: Token

    /// A new token, swapped in only once stored; the old one keeps working if the write fails.
    /// Running listeners keep their port and refuse the old token from the next request on.
    func regenerateToken() async {
        do {
            let fresh = try await tokenStore.regenerate()
            setToken(fresh)
            tokenFailed = false
            apply()
        } catch {
            tokenFailed = true
        }
    }

    private func setToken(_ value: String) {
        tokenBox.value = value
        token = value
    }

    private func ensureToken() {
        guard tokenTask == nil else { return }
        tokenTask = Task { [weak self, tokenStore] in
            do {
                let value = try await tokenStore.ensure()
                guard let self else { return }
                self.tokenTask = nil
                self.setToken(value)
                self.tokenFailed = false
                self.apply()
            } catch {
                guard let self else { return }
                self.tokenFailed = true
                self.apply()
                // A locked Keychain is transient: try again later, never generate a replacement.
                try? await Task.sleep(for: Self.tokenRetryDelay)
                self.tokenTask = nil
                if !Task.isCancelled, self.started { self.apply() }
            }
        }
    }

    // MARK: Apply

    func apply() {
        guard canListen, started else { return }
        interfaces = interfaceProvider()
        for endpoint in [ServiceEndpoint.rpc, .mcp] {
            guard preferences.isEnabled(endpoint) else {
                stopListener(endpoint)
                setStatus(.off, for: endpoint)
                continue
            }
            guard token != nil else {
                stopListener(endpoint)
                setStatus(tokenFailed ? .keychainUnavailable : .starting, for: endpoint)
                ensureToken()
                continue
            }
            let config = Config(network: preferences.listenAddress, port: preferences.port(for: endpoint))
            if let current = running[endpoint], current.config == config {
                // Same listener; refresh the URLs in case this Mac's addresses changed.
                if case .listening = status(for: endpoint) {
                    setStatus(.listening(urls(for: endpoint, config: config)), for: endpoint)
                }
                continue
            }
            stopListener(endpoint)
            startListener(endpoint, config: config)
        }
    }

    private func startListener(_ endpoint: ServiceEndpoint, config: Config) {
        generation += 1
        let generation = generation
        let router = ServiceRouter(
            endpoint: endpoint, tokenBox: tokenBox, appVersion: appVersion,
            refresh: endpoint == .mcp ? source.refresh : nil, data: source.fetch
        )
        let listener = ServiceListener(
            host: ServiceAddresses.bindHost(for: config.network),
            port: UInt16(config.port),
            admitted: ServiceAddresses.admitted(for: config.network)
        ) { request in
            await router.respond(to: request)
        }
        running[endpoint] = Running(config: config, listener: listener, generation: generation)
        setStatus(.starting, for: endpoint)
        let release = releasing[config.port]?.task
        Task { [weak self] in
            await release?.value
            // Superseded (or stopped) while the port was being released: never start it.
            guard let self, self.running[endpoint]?.generation == generation else { return }
            listener.start { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.listenerChanged(endpoint, generation: generation, state: state)
                }
            }
        }
    }

    private func listenerChanged(_ endpoint: ServiceEndpoint, generation: Int, state: ServiceListener.State) {
        // A superseded listener's late callbacks change nothing.
        guard let current = running[endpoint], current.generation == generation else { return }
        switch state {
        case .starting:
            setStatus(.starting, for: endpoint)
        case .ready:
            setStatus(.listening(urls(for: endpoint, config: current.config)), for: endpoint)
        case .failed(let failure):
            stopListener(endpoint)
            setStatus(.failed(failure), for: endpoint)
        case .stopped:
            break
        }
    }

    /// Stops a listener and remembers its port until the system has released it, so the next
    /// listener on that port waits instead of failing with "address in use".
    private func stopListener(_ endpoint: ServiceEndpoint) {
        guard let old = running.removeValue(forKey: endpoint) else { return }
        let port = old.config.port
        let previous = releasing[port]?.task
        generation += 1
        let id = generation
        let task = Task { [weak self] in
            await previous?.value
            await old.listener.stopAndWait()
            guard let self, self.releasing[port]?.id == id else { return }
            self.releasing[port] = nil
        }
        releasing[port] = Release(id: id, task: task)
    }

    private func setStatus(_ status: Status, for endpoint: ServiceEndpoint) {
        switch endpoint {
        case .rpc: if rpcStatus != status { rpcStatus = status }
        case .mcp: if mcpStatus != status { mcpStatus = status }
        }
    }

    private func urls(for endpoint: ServiceEndpoint, config: Config) -> [String] {
        let path = endpoint == .rpc ? "/v1/status" : "/mcp"
        return ServiceAddresses.clientHosts(for: config.network, among: interfaces)
            .map { "http://\($0):\(config.port)\(path)" }
    }
}

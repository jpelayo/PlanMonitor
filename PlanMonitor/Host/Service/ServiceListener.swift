import Foundation
import Network

/// One TCP listener with the minimal HTTP/1.x reader in front of a `ServiceRouter` (plan §3).
///
/// Every piece of mutable state lives on `queue`, so the class needs no lock. Limits: 8 concurrent
/// connections (the 9th gets 503), a 10-second **total** deadline per connection, one request per
/// connection, `Connection: close` always. `stop()` cancels the listener and every accepted
/// connection, so nothing outlives a Settings change or quit.
nonisolated final class ServiceListener: @unchecked Sendable {
    enum State: Sendable, Equatable {
        case starting
        case ready(port: UInt16)
        case failed(ServiceListenerFailure)
        case stopped
    }

    static let maxConnections = 8
    static let deadline: TimeInterval = 10

    let host: String
    let requestedPort: UInt16
    /// Peers outside this network (and outside 127/8) are closed unanswered; `nil` admits everyone.
    let admitted: ServiceNetwork?
    private let handler: @Sendable (ServiceHTTPRequest) async -> ServiceHTTPResponse
    private let queue: DispatchQueue
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stateHandler: (@Sendable (State) -> Void)?
    /// True once the NWListener reached `.cancelled` — its port is free again.
    private var released = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        host: String,
        port: UInt16,
        admitted: ServiceNetwork? = nil,
        handler: @escaping @Sendable (ServiceHTTPRequest) async -> ServiceHTTPResponse
    ) {
        self.host = host
        self.requestedPort = port
        self.admitted = admitted
        self.handler = handler
        self.queue = DispatchQueue(label: "com.infinitecontext.plantracker.service.\(host).\(port)")
    }

    /// Starts listening. `onState` is called on the listener's queue.
    func start(onState: @escaping @Sendable (State) -> Void) {
        queue.async { [self] in
            stateHandler = onState
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let port = NWEndpoint.Port(rawValue: requestedPort) ?? .any
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
            let listener: NWListener
            do {
                listener = try NWListener(using: parameters)
            } catch {
                report(.failed(ServiceListenerFailure(error)))
                return
            }
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.report(.ready(port: listener.port?.rawValue ?? self.requestedPort))
                case .failed(let error), .waiting(let error):
                    self.report(.failed(ServiceListenerFailure(error)))
                    listener.cancel()
                case .cancelled:
                    self.released = true
                    self.releaseWaiters.forEach { $0.resume() }
                    self.releaseWaiters.removeAll()
                    self.report(.stopped)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            report(.starting)
            listener.start(queue: queue)
        }
    }

    /// Cancels the listener and every open connection. Safe to call more than once.
    func stop() {
        queue.async { [self] in cancelAll() }
    }

    /// Stops, and returns only once the port is released — so a new listener on the same port does
    /// not race the old one for it (EADDRINUSE). Returns at once for a listener that never started.
    func stopAndWait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                let pending = listener != nil && !released
                cancelAll()
                if pending { releaseWaiters.append(continuation) } else { continuation.resume() }
            }
        }
    }

    private func cancelAll() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }

    /// For tests: how many connections are open right now.
    func openConnectionCount() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.connections.count) }
        }
    }

    private func report(_ state: State) {
        stateHandler?(state)
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        // Outside the chosen network: closed before a byte is read or written.
        guard admitted == nil || Self.peerAddress(connection.endpoint).map({ ServiceAddresses.admits($0, in: admitted) }) == true else {
            connection.cancel()
            return
        }
        let key = ObjectIdentifier(connection)
        if connections.count >= Self.maxConnections {
            // Over the cap: answer and close without reading anything.
            connection.start(queue: queue)
            send(.error(503, "busy", headers: [("Retry-After", "1")]), on: connection, key: nil, omitBody: false)
            return
        }
        connections[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.connections[key] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        // Total deadline, not per read: a slow client cannot hold a slot by trickling bytes.
        queue.asyncAfter(deadline: .now() + Self.deadline) { [weak self, weak connection] in
            guard let self, let connection, self.connections[key] != nil else { return }
            self.send(.error(408, "timeout"), on: connection, key: key, omitBody: false)
        }
        receive(on: connection, key: key, buffer: Data())
    }

    private func receive(on connection: NWConnection, key: ObjectIdentifier, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self, self.connections[key] != nil else { return }
            var buffer = buffer
            if let content { buffer.append(content) }
            switch ServiceHTTPParser.parse(buffer) {
            case .incomplete:
                if isComplete || error != nil {
                    self.close(connection, key: key)
                } else {
                    self.receive(on: connection, key: key, buffer: buffer)
                }
            case .failure(let status, let code):
                self.send(.error(status, code), on: connection, key: key, omitBody: false)
            case .complete(let request):
                let handler = self.handler
                Task {
                    let response = await handler(request)
                    self.queue.async {
                        guard self.connections[key] != nil else { return }
                        self.send(response, on: connection, key: key, omitBody: request.method == "HEAD")
                    }
                }
            }
        }
    }

    private func send(_ response: ServiceHTTPResponse, on connection: NWConnection, key: ObjectIdentifier?, omitBody: Bool) {
        if let key { connections[key] = nil }
        connection.send(content: response.serialized(omitBody: omitBody), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func close(_ connection: NWConnection, key: ObjectIdentifier) {
        connections[key] = nil
        connection.cancel()
    }

    /// The peer's IPv4 address in host order (an IPv4-mapped IPv6 address counts); `nil` otherwise.
    static func peerAddress(_ endpoint: NWEndpoint) -> UInt32? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        let bytes: [UInt8]
        switch host {
        case .ipv4(let address):
            bytes = Array(address.rawValue)
        case .ipv6(let address):
            let raw = Array(address.rawValue)
            guard raw.count == 16, raw[0..<10].allSatisfy({ $0 == 0 }), raw[10] == 0xff, raw[11] == 0xff else { return nil }
            bytes = Array(raw[12..<16])
        default:
            return nil
        }
        guard bytes.count == 4 else { return nil }
        return bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// Why a listener could not run, in words Settings can show.
nonisolated enum ServiceListenerFailure: Sendable, Equatable {
    case portInUse
    case addressUnavailable
    case permissionDenied
    case other(Int32)

    init(_ error: Error) {
        if case .posix(let code) = error as? NWError {
            self.init(posix: code.rawValue)
        } else {
            self = .other(-1)
        }
    }

    init(posix code: Int32) {
        switch code {
        case EADDRINUSE: self = .portInUse
        case EADDRNOTAVAIL: self = .addressUnavailable
        case EACCES, EPERM: self = .permissionDenied
        default: self = .other(code)
        }
    }
}

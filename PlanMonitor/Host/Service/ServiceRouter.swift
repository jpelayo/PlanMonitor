import Foundation

/// What the router reads at request time: the enabled providers' reports, in `ProviderID` order,
/// and every provider id the app knows (to tell "disabled" from "unknown").
nonisolated struct ServiceDataset: Sendable, Equatable {
    var reports: [ServiceProviderReport]
    var known: [String]
    var now: Date
}

/// Fetches the dataset — on the main actor, where the view models live. One call per request;
/// the listener's connection cap (8) bounds how many can be queued there at once.
typealias ServiceDataSource = @concurrent @Sendable () async -> ServiceDataset

/// Holds the source where a main-actor owner keeps it, so it crosses to the listener as Sendable.
nonisolated struct ServiceDataBox: Sendable {
    let fetch: ServiceDataSource
    let refresh: ServiceRefreshAction?
}

nonisolated enum ServiceEndpoint: String, Sendable {
    case rpc
    case mcp
}

/// Turns a request into a response. Order matters: browsers are refused before anything else, then
/// the token is checked, and only then does the path decide anything — so an unauthenticated caller
/// learns nothing, not even which paths exist.
/// The current token, shared by both running listeners: regenerating swaps it here, so a new token
/// takes effect on the next request without restarting a listener (a restart raced the old one for
/// its port, 2026-12-08).
nonisolated final class ServiceTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String

    init(_ value: String) { _value = value }

    var value: String {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

nonisolated struct ServiceRouter: Sendable {
    let endpoint: ServiceEndpoint
    let tokenBox: ServiceTokenBox
    let appVersion: String
    let data: ServiceDataSource
    /// Only the MCP endpoint's `refresh` tool uses it; the status port never starts anything.
    let refresh: ServiceRefreshAction?

    init(
        endpoint: ServiceEndpoint, tokenBox: ServiceTokenBox, appVersion: String,
        refresh: ServiceRefreshAction? = nil, data: @escaping ServiceDataSource
    ) {
        self.endpoint = endpoint
        self.tokenBox = tokenBox
        self.appVersion = appVersion
        self.refresh = refresh
        self.data = data
    }

    init(
        endpoint: ServiceEndpoint, token: String, appVersion: String,
        refresh: ServiceRefreshAction? = nil, data: @escaping ServiceDataSource
    ) {
        self.init(endpoint: endpoint, tokenBox: ServiceTokenBox(token), appVersion: appVersion, refresh: refresh, data: data)
    }

    var token: String { tokenBox.value }

    func respond(to request: ServiceHTTPRequest) async -> ServiceHTTPResponse {
        // DNS-rebinding defence (MCP spec): browsers always send Origin, real clients never do.
        // Refused whatever its value, `null` included.
        if request.header("origin") != nil {
            return .error(403, "origin")
        }
        guard Self.authorized(request, token: token) else {
            return .error(401, "unauthorized", headers: [("WWW-Authenticate", "Bearer")])
        }
        switch endpoint {
        case .rpc: return await rpc(request)
        case .mcp: return await mcp(request)
        }
    }

    // MARK: Auth

    static func authorized(_ request: ServiceHTTPRequest, token: String) -> Bool {
        guard !token.isEmpty, let header = request.header("authorization") else { return false }
        let prefix = "Bearer "
        guard header.count > prefix.count,
              header.prefix(prefix.count).lowercased() == prefix.lowercased() else { return false }
        return constantTimeEqual(String(header.dropFirst(prefix.count)), token)
    }

    /// Compares every byte whatever the first mismatch, so timing says nothing about the token.
    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        var difference = UInt8(truncatingIfNeeded: a.count ^ b.count)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            difference |= x ^ y
        }
        return difference == 0
    }

    // MARK: RPC

    private func rpc(_ request: ServiceHTTPRequest) async -> ServiceHTTPResponse {
        guard request.method == "GET" || request.method == "HEAD" else {
            return .error(405, "method", headers: [("Allow", "GET, HEAD")])
        }
        let prefix = "/v1/status"
        if request.path == prefix || request.path == prefix + "/" {
            let dataset = await data()
            return .json(ServiceSnapshot.all(dataset.reports, now: dataset.now))
        }
        guard request.path.hasPrefix(prefix + "/") else { return .error(404, "notFound") }
        let id = String(request.path.dropFirst(prefix.count + 1))
        let dataset = await data()
        // The billing split, as the MCP tools (user choice 2026-12-08); `/v1/status` keeps everything.
        // No provider id is `sub` or `payg`, so these never shadow one.
        if id == "sub" { return .json(ServiceSnapshot.sub(dataset.reports, now: dataset.now)) }
        if id == "payg" { return .json(ServiceSnapshot.payg(dataset.reports, now: dataset.now)) }
        if id == "pace" { return .json(ServiceSnapshot.pace(dataset.reports, now: dataset.now)) }
        switch Self.lookup(id, in: dataset) {
        case .success(let report): return .json(ServiceSnapshot.one(report, now: dataset.now))
        case .failure(let code): return .error(404, code.rawValue)
        }
    }

    enum LookupError: String, Error {
        case unknown
        case disabled
    }

    static func lookup(_ id: String, in dataset: ServiceDataset) -> Result<ServiceProviderReport, LookupError> {
        if let report = dataset.reports.first(where: { $0.id == id }) { return .success(report) }
        return .failure(dataset.known.contains(id) ? .disabled : .unknown)
    }

    // MARK: MCP

    private func mcp(_ request: ServiceHTTPRequest) async -> ServiceHTTPResponse {
        guard request.path == "/mcp" else { return .error(404, "notFound") }
        guard request.method == "POST" else {
            // No SSE stream is offered: the spec lets a server answer GET with 405.
            return .error(405, "method", headers: [("Allow", "POST")])
        }
        return await ServiceMCP(appVersion: appVersion, data: data, refresh: refresh).handle(request)
    }
}

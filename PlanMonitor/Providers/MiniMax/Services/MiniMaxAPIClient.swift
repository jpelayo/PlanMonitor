import Foundation

nonisolated enum MiniMaxAPIError: Error, LocalizedError, Equatable {
    case noCredential
    /// Refused: HTTP 401/403, or `base_resp.status_code` 1004 ("login fail") / 2049 (invalid key).
    case unauthorized
    /// The key works but carries no Token Plan — a pay-as-you-go key, or a plan that ended.
    case noTokenPlan
    case rateLimited(retryAfter: TimeInterval?)
    case network(String)
    case invalidResponse(statusCode: Int)
    /// Any other nonzero `base_resp.status_code`.
    case apiError(code: Int)
    case invalidPayload(reason: String)

    var errorDescription: String? {
        switch self {
        case .noCredential:
            String(localized: "Not connected. Add a MiniMax Token Plan key.")
        case .unauthorized:
            String(localized: "This key was revoked, has expired or is not valid.")
        case .noTokenPlan:
            String(localized: "This key has no Token Plan. Use the key from Account › Token Plan.")
        case .rateLimited:
            String(localized: "MiniMax is rate limiting requests. Backing off.")
        case .network(let reason):
            String(localized: "Network error: \(reason)")
        case .invalidResponse(let statusCode):
            String(localized: "Unexpected response from MiniMax (HTTP \(statusCode)).")
        case .apiError(let code):
            String(localized: "MiniMax returned error \(code).")
        case .invalidPayload(let reason):
            String(localized: "MiniMax changed its response format: \(reason)")
        }
    }

    /// Transient failures keep the cached snapshot and back off; definitive ones mean the key
    /// itself must change.
    var isTransient: Bool {
        switch self {
        case .network, .rateLimited, .invalidResponse, .apiError, .invalidPayload: true
        case .noCredential, .unauthorized, .noTokenPlan: false
        }
    }
}

/// Read-only client for the one thing a Token Plan key reads here:
/// `GET https://api.minimax.io/v1/token_plan/remains` (MiniMax Token Plan FAQ; probed 2026-12-08).
/// Global region only (user decision, 2026-12-08).
///
/// `request` hardcodes GET and the host. The key travels only in the `Authorization` header —
/// never in a URL, a log, or a snapshot.
actor MiniMaxAPIClient {
    private static let host = "api.minimax.io"
    static let remainsURL = URL(string: "https://api.minimax.io/v1/token_plan/remains")!
    private static let maxResponseBytes = 1024 * 1024
    /// `base_resp.status_code` values that mean the key itself is refused.
    static let refusedCodes: Set<Int> = [1004, 2049]

    private let session: URLSession
    private let decoder = JSONDecoder()
    private var credential: String?

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpAdditionalHeaders = [
                "Accept": "application/json",
                "User-Agent": Self.userAgent
            ]
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config)
        }
    }

    private static var userAgent: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return "PlanMonitor/\(version) (macOS)"
    }

    func setCredential(_ key: String?) {
        credential = key
    }

    /// The plan's windows. With `credential`, validates a candidate key without storing it — the
    /// connect flow.
    func fetchUsage(credential overrideCredential: String? = nil) async throws -> MiniMaxUsage {
        guard let token = overrideCredential ?? credential else {
            throw MiniMaxAPIError.noCredential
        }
        let url = Self.remainsURL
        guard url.host == Self.host, url.scheme == "https" else {
            throw MiniMaxAPIError.invalidResponse(statusCode: -1)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"                       // the only method this client speaks
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw MiniMaxAPIError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw MiniMaxAPIError.invalidResponse(statusCode: -1)
        }
        switch http.statusCode {
        case 200...299:
            break
        case 401, 403:
            throw MiniMaxAPIError.unauthorized
        case 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw MiniMaxAPIError.rateLimited(retryAfter: retry)
        default:
            throw MiniMaxAPIError.invalidResponse(statusCode: http.statusCode)
        }

        guard data.count <= Self.maxResponseBytes else {
            throw MiniMaxAPIError.invalidPayload(reason: "response too large")
        }
        let decoded: MiniMaxRemainsResponse
        do {
            decoded = try decoder.decode(MiniMaxRemainsResponse.self, from: data)
        } catch {
            throw MiniMaxAPIError.invalidPayload(reason: String(describing: error))
        }
        return try Self.usage(from: decoded)
    }

    /// The body decides, since a refused key still answers HTTP 200.
    static func usage(from response: MiniMaxRemainsResponse) throws -> MiniMaxUsage {
        if let code = response.baseResp?.statusCode, code != 0 {
            throw refusedCodes.contains(code) ? MiniMaxAPIError.unauthorized : MiniMaxAPIError.apiError(code: code)
        }
        guard let usage = response.usage else {
            // A successful reply with no window: the key has no Token Plan. An odd body with no
            // `base_resp` at all is the API changing shape, which is transient.
            throw response.baseResp == nil
                ? MiniMaxAPIError.invalidPayload(reason: "no model_remains")
                : MiniMaxAPIError.noTokenPlan
        }
        return usage
    }
}

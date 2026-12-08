import Foundation

/// MCP over Streamable HTTP, JSON responses only (spec 2025-06-18; plan §5). The tools answer
/// instantly from data already in memory, so no SSE stream and no session id are needed.
nonisolated struct ServiceMCP: Sendable {
    static let supportedVersions = ["2025-06-18", "2025-03-26"]
    static let latestVersion = "2025-06-18"
    /// What a request without `MCP-Protocol-Version` is taken to speak (spec compatibility rule).
    static let assumedVersion = "2025-03-26"

    let appVersion: String
    let data: ServiceDataSource

    func handle(_ request: ServiceHTTPRequest) async -> ServiceHTTPResponse {
        guard let message = ServiceJSON.parse(request.body) else {
            return .json(Self.error(id: .null, code: -32700, message: "Parse error"), status: 400)
        }
        guard case .object = message else {
            // Batches were removed in 2025-06-18; anything but one object is invalid.
            return .json(Self.error(id: .null, code: -32600, message: "Invalid Request"), status: 400)
        }

        let method = message["method"]?.stringValue
        if method != "initialize" {
            let version = request.header("mcp-protocol-version") ?? Self.assumedVersion
            guard Self.supportedVersions.contains(version) else {
                return .json(Self.error(id: message["id"] ?? .null, code: -32600, message: "Unsupported protocol version"), status: 400)
            }
        }

        // A notification (no id) or a response from the client: accepted, nothing to say.
        guard let id = message["id"], let method else {
            return ServiceHTTPResponse(status: 202)
        }
        let params = message["params"]
        let reply: ServiceJSON
        switch method {
        case "initialize":
            reply = Self.result(id: id, initialize(params))
        case "ping":
            reply = Self.result(id: id, .emptyObject)
        case "tools/list":
            reply = Self.result(id: id, Self.toolList)
        case "tools/call":
            reply = await call(id: id, params: params)
        default:
            reply = Self.error(id: id, code: -32601, message: "Method not found")
        }
        return .json(reply)
    }

    // MARK: initialize

    private func initialize(_ params: ServiceJSON?) -> ServiceJSON {
        let requested = params?["protocolVersion"]?.stringValue
        let version = requested.flatMap { Self.supportedVersions.contains($0) ? $0 : nil } ?? Self.latestVersion
        return .object([
            ("protocolVersion", .string(version)),
            ("capabilities", .object([("tools", .emptyObject)])),
            ("serverInfo", .object([("name", .string("PlanMonitor")), ("version", .string(appVersion))])),
            ("instructions", .string(Self.instructions)),
        ])
    }

    /// Read by the model once per session: what the numbers mean, so it can route without guessing.
    static let instructions = """
    PlanMonitor reports AI-provider quota and money left, read from the user's own accounts. \
    Units: % of quota (used/left, integers), money (major units, 'cur'), Unix seconds. \
    Per window: ttr = seconds to reset; rate = %/hour that can still be spent and land at 100% at reset; \
    expected = % of the window elapsed (where steady use would be); pace = used/expected \
    (1.00 on pace, <1 room, >1 runs out early; pace×100 = % used at reset at this rate); out = seconds to 100% when pace>1. \
    Per provider avail: now = % usable now (tightest window, 'bind'), free = seconds until it resets, slack = % projected unused at reset (negative = runs out early). \
    Top level rank (keys in rankKeys) orders quota providers best-first; paid lists pay-as-you-go balances. \
    Pick rank[0]; if its now is too low take the next; if all are 0 wait 'free' or use paid. \
    Figures are as fresh as each provider's 'updated'; projections assume steady use.
    """

    // MARK: tools

    static let providerIDs = ProviderID.allCases.map(\.rawValue)

    static var toolList: ServiceJSON {
        .object([("tools", .array([
            .object([
                ("name", .string("get_usage")),
                ("description", .string("Quota windows, money, availability and the cross-provider ranking, as compact JSON. Optional 'provider' limits it to one.")),
                ("inputSchema", .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("provider", .object([
                            ("type", .string("string")),
                            ("enum", .array(providerIDs.map(ServiceJSON.string))),
                        ])),
                    ])),
                    ("additionalProperties", .bool(false)),
                ])),
            ]),
            .object([
                ("name", .string("list_providers")),
                ("description", .string("Enabled providers and their connection state.")),
                ("inputSchema", .object([
                    ("type", .string("object")),
                    ("properties", .emptyObject),
                    ("additionalProperties", .bool(false)),
                ])),
            ]),
        ]))])
    }

    private func call(id: ServiceJSON, params: ServiceJSON?) async -> ServiceJSON {
        guard let name = params?["name"]?.stringValue else {
            return Self.error(id: id, code: -32602, message: "Missing tool name")
        }
        let arguments = params?["arguments"]
        if let arguments, case .object = arguments {} else if arguments != nil, arguments != .null {
            return Self.error(id: id, code: -32602, message: "Arguments must be an object")
        }

        switch name {
        case "get_usage":
            let dataset = await data()
            guard let provider = arguments?["provider"] else {
                return Self.result(id: id, Self.toolText(ServiceSnapshot.all(dataset.reports, now: dataset.now)))
            }
            guard let providerID = provider.stringValue else {
                return Self.error(id: id, code: -32602, message: "'provider' must be a string")
            }
            switch ServiceRouter.lookup(providerID, in: dataset) {
            case .success(let report):
                return Self.result(id: id, Self.toolText(ServiceSnapshot.one(report, now: dataset.now)))
            case .failure(let code):
                return Self.result(id: id, Self.toolText(ServiceSnapshot.error(code.rawValue), isError: true))
            }
        case "list_providers":
            let dataset = await data()
            let list = ServiceJSON.object(dataset.reports.map {
                ServiceJSON.Member(key: $0.id, value: .string($0.state.rawValue))
            })
            return Self.result(id: id, Self.toolText(.object([("providers", list)])))
        default:
            return Self.error(id: id, code: -32602, message: "Unknown tool")
        }
    }

    // MARK: JSON-RPC envelopes

    /// One text content item: the compact JSON itself, which models read well.
    static func toolText(_ json: ServiceJSON, isError: Bool = false) -> ServiceJSON {
        .object([
            ("content", .array([.object([("type", .string("text")), ("text", .string(json.encoded))])])),
            ("isError", isError ? .bool(true) : nil),
        ])
    }

    /// `id` echoed exactly as received — a number stays a number, a string a string.
    static func result(id: ServiceJSON, _ result: ServiceJSON) -> ServiceJSON {
        .object([("jsonrpc", .string("2.0")), ("id", id), ("result", result)])
    }

    static func error(id: ServiceJSON, code: Int, message: String) -> ServiceJSON {
        .object([
            ("jsonrpc", .string("2.0")),
            ("id", id),
            ("error", .object([("code", .int(code)), ("message", .string(message))])),
        ])
    }
}

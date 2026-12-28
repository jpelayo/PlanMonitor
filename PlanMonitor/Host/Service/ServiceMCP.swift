import Foundation

/// MCP over Streamable HTTP, JSON responses only (spec 2025-06-18; plan §5). The tools answer
/// instantly from data already in memory — `refresh`, the only one that starts a fetch, within
/// 8 seconds — so no SSE stream and no session id are needed.
nonisolated struct ServiceMCP: Sendable {
    static let supportedVersions = ["2025-06-18", "2025-03-26"]
    static let latestVersion = "2025-06-18"
    /// What a request without `MCP-Protocol-Version` is taken to speak (spec compatibility rule).
    static let assumedVersion = "2025-03-26"

    let appVersion: String
    let data: ServiceDataSource
    var refresh: ServiceRefreshAction?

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
    Every provider is either sub_based (a subscription with quota windows; it may also show credit or extra usage, \
    but it stays sub_based) or payg_based (pay-as-you-go money only). \
    get_sub_usage returns sub_based providers only, get_payg_usage payg_based ones only; get_usage returns both in one call, \
    each provider tagged 'billing' (rank covers sub_based, paid covers payg_based). \
    opencodego is the OpenCode Go subscription's limits; opencode is the credit shared by OpenCode Go and OpenCode Zen. \
    get_pace returns only over-use and under-use: every sub_based window with a pace line, split into over and under; \
    its 'requests' is the recommendation per plan, how many requests to send it now, from its weekly and monthly windows: \
    ANY = every bar more than 8 hours behind its pace line (use it freely), SOME = a bar within 8 hours of its line (only what is needed), \
    NONE = a bar more than 8 hours ahead of its line, or a window used up (send nothing). \
    A window whose used is above its expected (the white pace line) is OVER-USED, however early in the window: \
    it is being used faster than it refills ('over': true; avail.over lists such windows). Below the line is under-used (room to spare). \
    Units: % of quota (used/left, integers), money (major units, 'cur'), Unix seconds. \
    Per window: ttr = seconds to reset; rate = %/hour that can still be spent and land at 100% at reset; \
    expected = % of the window elapsed (where steady use would be); pace = used/expected \
    (1.00 on pace, <1 room, >1 runs out early; pace×100 = % used at reset at this rate); out = seconds to 100% when pace>1. \
    Per provider avail: now = % usable now (tightest window, 'bind'), free = seconds until it resets, slack = % projected unused at reset (negative = runs out early). \
    get_sub_usage's rank (keys in rankKeys) orders sub_based providers best-first; get_payg_usage's paid (keys in paidKeys) lists balances richest-first. \
    Pick rank[0]; if its now is too low take the next; if all are 0 wait 'free' or use a payg_based provider. \
    Figures are as fresh as each provider's 'updated'; projections assume steady use. \
    They are read automatically every few minutes; refresh reads new ones now, for when 'updated' is too old.
    """

    // MARK: tools

    static func usageTool(_ name: String, _ billing: ServiceBilling, _ description: String) -> ServiceJSON {
        .object([
            ("name", .string(name)),
            ("description", .string(description)),
            ("inputSchema", .object([
                ("type", .string("object")),
                ("properties", .object([
                    ("provider", .object([
                        ("type", .string("string")),
                        ("enum", .array(ProviderID.ids(billing).map(ServiceJSON.string))),
                    ])),
                ])),
                ("additionalProperties", .bool(false)),
            ])),
        ])
    }

    static func noArguments(_ name: String, _ description: String) -> ServiceJSON {
        .object([
            ("name", .string(name)),
            ("description", .string(description)),
            ("inputSchema", .object([
                ("type", .string("object")),
                ("properties", .emptyObject),
                ("additionalProperties", .bool(false)),
            ])),
        ])
    }

    static var toolList: ServiceJSON {
        .object([("tools", .array([
            .object([
                ("name", .string("get_usage")),
                ("description", .string("Every enabled provider in one call (sub_based and payg_based, each tagged 'billing'): quota windows, money, availability, the sub_based ranking and the payg_based balances. Compact JSON. Optional 'provider' limits it to one.")),
                ("inputSchema", .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("provider", .object([
                            ("type", .string("string")),
                            ("enum", .array(ProviderID.allServiceIDs.map(ServiceJSON.string))),
                        ])),
                    ])),
                    ("additionalProperties", .bool(false)),
                ])),
            ]),
            noArguments("get_pace", "Over-use and under-use only: every sub_based window with a pace line, split into 'over' (used above the line: being used faster than it refills, worst first) and 'under' (below it: room to spare, most first). A window is under only when the plan's longer windows (its week, its month) are under too. Rows follow paceKeys. 'requests' is the recommendation per plan, {provider:word}, for how many requests to send it now, judged on its weekly and monthly windows, by the worst: ANY = every bar more than 8 hours behind its pace line (use it freely); SOME = a bar within 8 hours of its line, either side (only what is needed); NONE = a bar more than 8 hours ahead of its line, or any window used up (send nothing). In a window's first or last 8 hours that 16-hour band is its first or last 16 hours. A plan not listed has no weekly or monthly pace line to judge."),
            usageTool("get_sub_usage", .sub, "Subscription (sub_based) providers only: quota windows, availability, the ranking across them, and any credit or extra usage their plan shows. Compact JSON. Optional 'provider' limits it to one."),
            usageTool("get_payg_usage", .payg, "Pay-as-you-go (payg_based) providers only: balances, spend and budgets. Compact JSON. Optional 'provider' limits it to one."),
            .object([
                ("name", .string("list_providers")),
                ("description", .string("Enabled providers and their connection state, grouped as sub_based and payg_based.")),
                ("inputSchema", .object([
                    ("type", .string("object")),
                    ("properties", .emptyObject),
                    ("additionalProperties", .bool(false)),
                ])),
            ]),
            .object([
                ("name", .string("refresh")),
                ("description", .string("Reads new figures now from the providers themselves: every enabled provider, or the one in 'provider'. Use it only when 'updated' is too old. Takes up to 8 seconds and returns no figures: call get_pace or get_usage next. Answers {done, pending, failed, recent}: done = new figures are in; pending = still being read, it carries on by itself (look again in a few seconds); failed = {provider:code}, no new figures; recent = refreshed less than a minute ago, nothing started.")),
                ("inputSchema", .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("provider", .object([
                            ("type", .string("string")),
                            ("enum", .array(ProviderID.allServiceIDs.map(ServiceJSON.string))),
                        ])),
                    ])),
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
            return await usage(id: id, arguments: arguments, billing: nil)
        case "get_pace":
            let dataset = await data()
            return Self.result(id: id, Self.toolText(ServiceSnapshot.pace(dataset.reports, now: dataset.now)))
        case "get_sub_usage":
            return await usage(id: id, arguments: arguments, billing: .sub)
        case "get_payg_usage":
            return await usage(id: id, arguments: arguments, billing: .payg)
        case "list_providers":
            let dataset = await data()
            let groups = ServiceBilling.allCases.map { billing in
                ServiceJSON.Member(key: billing.rawValue, value: .object(dataset.reports.filter { $0.billing == billing }.map {
                    ServiceJSON.Member(key: $0.id, value: .string($0.state.rawValue))
                }))
            }
            return Self.result(id: id, Self.toolText(.object(groups)))
        case "refresh":
            return await refreshed(id: id, arguments: arguments)
        default:
            return Self.error(id: id, code: -32602, message: "Unknown tool")
        }
    }

    /// Every enabled provider, or one; an unknown or disabled one is refused as `get_usage` does.
    private func refreshed(id: ServiceJSON, arguments: ServiceJSON?) async -> ServiceJSON {
        guard let refresh else {
            return Self.result(id: id, Self.toolText(ServiceSnapshot.error("unavailable"), isError: true))
        }
        guard let provider = arguments?["provider"] else {
            return Self.result(id: id, Self.toolText(await refresh(nil).json))
        }
        guard let providerID = provider.stringValue else {
            return Self.error(id: id, code: -32602, message: "'provider' must be a string")
        }
        if case .failure(let code) = ServiceRouter.lookup(providerID, in: await data()) {
            return Self.result(id: id, Self.toolText(ServiceSnapshot.error(code.rawValue), isError: true))
        }
        return Self.result(id: id, Self.toolText(await refresh(providerID).json))
    }

    /// One billing kind's figures, or both (`nil`, `get_usage`); a provider of the other kind is
    /// refused with its billing, which names its tool.
    private func usage(id: ServiceJSON, arguments: ServiceJSON?, billing: ServiceBilling?) async -> ServiceJSON {
        let dataset = await data()
        guard let provider = arguments?["provider"] else {
            let json: ServiceJSON
            switch billing {
            case .sub: json = ServiceSnapshot.sub(dataset.reports, now: dataset.now)
            case .payg: json = ServiceSnapshot.payg(dataset.reports, now: dataset.now)
            case nil: json = ServiceSnapshot.all(dataset.reports, now: dataset.now)
            }
            return Self.result(id: id, Self.toolText(json))
        }
        guard let providerID = provider.stringValue else {
            return Self.error(id: id, code: -32602, message: "'provider' must be a string")
        }
        if let billing, let other = ProviderID.billing(ofServiceID: providerID), other != billing {
            return Self.result(id: id, Self.toolText(ServiceSnapshot.error(other.rawValue), isError: true))
        }
        switch ServiceRouter.lookup(providerID, in: dataset) {
        case .success(let report):
            return Self.result(id: id, Self.toolText(ServiceSnapshot.one(report, now: dataset.now)))
        case .failure(let code):
            return Self.result(id: id, Self.toolText(ServiceSnapshot.error(code.rawValue), isError: true))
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

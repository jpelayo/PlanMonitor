import Foundation

/// What a provider export hands the Service: an **allow-list** of plain values. Nothing here is a
/// domain type, so a field added to a provider model later can never leak by accident — it has to
/// be copied in here on purpose. Only enums, numbers, dates and fixed vocabulary; the only
/// free text is model/bucket names a provider's own API reports (Google AI, Codex, Claude scoped).
nonisolated enum ServiceState: String, Sendable {
    case connected
    case connecting
    case signedOut
    case invalidKey
    case setupNeeded
    case error
}

/// One quota window, as the dropdown draws it. `used` is 0…100.
nonisolated struct ServiceWindow: Sendable, Equatable {
    var id: String
    /// A model or bucket name from the provider's API — never anything the user typed.
    var label: String?
    /// Google AI's group name, verbatim from agy.
    var group: String?
    var used: Double
    var resetsAt: Date?
    /// The window's length, when known. With `resetsAt` it gives `ttr`; with `marker` the pace.
    var duration: TimeInterval?
    /// True exactly where the dropdown draws the white pace marker: only those get `expected`/`pace`.
    var marker: Bool

    init(
        id: String,
        label: String? = nil,
        group: String? = nil,
        used: Double,
        resetsAt: Date?,
        duration: TimeInterval?,
        marker: Bool
    ) {
        self.id = id
        self.label = label
        self.group = group
        self.used = min(max(used, 0), 100)
        self.resetsAt = resetsAt
        self.duration = duration
        self.marker = marker
    }
}

/// A money figure. Amounts in major units (dollars), at most 2 decimals on the wire.
nonisolated struct ServiceMoney: Sendable, Equatable {
    var id: String
    var left: Decimal?
    var used: Decimal?
    var limit: Decimal?
    var currency: String?
    var resetsAt: Date?

    init(
        id: String,
        left: Decimal? = nil,
        used: Decimal? = nil,
        limit: Decimal? = nil,
        currency: String? = nil,
        resetsAt: Date? = nil
    ) {
        self.id = id
        self.left = left
        self.used = used
        self.limit = limit
        self.currency = currency
        self.resetsAt = resetsAt
    }
}

/// System status as the dropdown's pill shows it, when it shows one.
nonisolated enum ServiceStatus: String, Sendable {
    case operational
    case degraded
    case outage
}

/// How a provider is paid for (user rule, 2026-12-08): every provider is exactly one, fixed by its id,
/// and the MCP tools never mix the two. A subscription provider's money (extra usage, plan credits)
/// stays with it; it does not make it pay-as-you-go.
nonisolated enum ServiceBilling: String, Sendable, CaseIterable {
    case sub = "sub_based"
    case payg = "payg_based"
}

extension ProviderID {
    nonisolated var billing: ServiceBilling {
        switch self {
        case .openrouter, .claudeapi: .payg
        case .claude, .codex, .grok, .opencode, .googleai, .minimax, .alibaba: .sub
        }
    }

    /// OpenCode Go's subscription limits (user rule, 2026-12-10). The Service's id only: the app has
    /// no such provider.
    nonisolated static let openCodeGoServiceID = "opencodego"

    /// The ids the Service serves this provider under. One each — its own — except OpenCode: the
    /// Go limits are `opencodego`, and `opencode` keeps the credit, which OpenCode Go and OpenCode
    /// Zen share.
    nonisolated var serviceIDs: [String] {
        self == .opencode ? [Self.openCodeGoServiceID, rawValue] : [rawValue]
    }

    /// Every id the Service knows, in `ProviderID` order.
    nonisolated static var allServiceIDs: [String] {
        allCases.flatMap(\.serviceIDs)
    }

    nonisolated static func billing(ofServiceID id: String) -> ServiceBilling? {
        allCases.first { $0.serviceIDs.contains(id) }?.billing
    }

    nonisolated static func ids(_ billing: ServiceBilling) -> [String] {
        allCases.filter { $0.billing == billing }.flatMap(\.serviceIDs)
    }
}

/// One provider's export.
nonisolated struct ServiceProviderReport: Sendable, Equatable {
    var id: String
    var state: ServiceState
    var updated: Date?
    var stale: Bool
    var status: ServiceStatus?
    /// A stable code, never the displayed message (those can carry raw `localizedDescription`).
    var error: String?
    /// A plan tier enum name (`pro`, `max`, …) — never a display name the server sent.
    var plan: String?
    var windows: [ServiceWindow]
    var money: [ServiceMoney]
    /// Fixed by the id (`ProviderID.billing(ofServiceID:)`); payg ones are listed in `paid`, not `rank`.
    var billing: ServiceBilling
    /// Today's tracked active-usage time, when session tracking is on.
    var sessionSeconds: Int?

    var paid: Bool { billing == .payg }

    init(
        id: String,
        state: ServiceState,
        updated: Date? = nil,
        stale: Bool = false,
        status: ServiceStatus? = nil,
        error: String? = nil,
        plan: String? = nil,
        windows: [ServiceWindow] = [],
        money: [ServiceMoney] = [],
        billing: ServiceBilling? = nil,
        sessionSeconds: Int? = nil
    ) {
        self.id = id
        self.state = state
        self.updated = updated
        self.stale = stale
        self.status = status
        self.error = error
        self.plan = plan
        self.windows = windows
        self.money = money
        self.billing = billing ?? ProviderID.billing(ofServiceID: id) ?? .sub
        self.sessionSeconds = sessionSeconds
    }
}

extension Decimal {
    /// For the wire only: a money value as a double, written with at most 2 decimals.
    nonisolated var serviceDouble: Double { NSDecimalNumber(decimal: self).doubleValue }

    /// Minor units (cents) to major units, for the providers that store cents.
    nonisolated static func fromMinorUnits(_ value: Int?, exponent: Int = 2) -> Decimal? {
        guard let value else { return nil }
        var result = Decimal(value)
        for _ in 0..<max(0, exponent) { result /= 10 }
        return result
    }
}

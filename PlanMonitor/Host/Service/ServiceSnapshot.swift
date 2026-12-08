import Foundation

/// The compact JSON, schema v1 (plan §6). Pure: reports in, JSON out, so both transports — RPC and
/// MCP — serve byte-identical figures and tests can pin the format.
///
/// Times are Unix seconds; percentages are integers, always **used** like the dropdowns (`left` is
/// the complement); `pace` and `rate` have 2 decimals; money at most 2 decimals with a dot. Absent
/// values are omitted, never `null`, except positional `rank` rows, which keep their shape.
nonisolated enum ServiceSnapshot {
    static let schemaVersion = 1
    static let rankKeys = ["id", "now", "slack", "pace", "free", "bind"]
    static let paidKeys = ["id", "amount", "cur"]

    /// Everything: every enabled provider, plus the ranking across them.
    static func all(_ reports: [ServiceProviderReport], now: Date) -> ServiceJSON {
        let rank = ServicePace.rank(reports, now: now)
        let paid = ServicePace.paid(reports)
        return .object([
            ("v", .int(schemaVersion)),
            ("at", .int(unix(now))),
            ("rankKeys", .array(rankKeys.map(ServiceJSON.string))),
            ("rank", .array(rank.map(rankRow))),
            ("paidKeys", .array(paidKeys.map(ServiceJSON.string))),
            ("paid", .array(paid.map(paidRow))),
            ("providers", .object(reports.map { ServiceJSON.Member(key: $0.id, value: provider($0, now: now)) })),
        ])
    }

    /// One provider, with the same envelope so a client parses both the same way.
    static func one(_ report: ServiceProviderReport, now: Date) -> ServiceJSON {
        .object([
            ("v", .int(schemaVersion)),
            ("at", .int(unix(now))),
            ("providers", .object([ServiceJSON.Member(key: report.id, value: provider(report, now: now))])),
        ])
    }

    static func error(_ code: String) -> ServiceJSON {
        .object([("error", .string(code))])
    }

    // MARK: Provider

    static func provider(_ report: ServiceProviderReport, now: Date) -> ServiceJSON {
        let availability = report.paid ? nil : ServicePace.availability(report.windows, now: now)
        return .object([
            ("state", .string(report.state.rawValue)),
            ("updated", report.updated.map { .int(unix($0)) }),
            ("stale", report.stale ? .bool(true) : nil),
            ("status", report.status.map { .string($0.rawValue) }),
            ("error", report.error.map(ServiceJSON.string)),
            ("plan", report.plan.map(ServiceJSON.string)),
            ("paid", report.paid ? .bool(true) : nil),
            ("session", report.sessionSeconds.map(ServiceJSON.int)),
            ("avail", availability.map(availabilityJSON)),
            ("windows", report.windows.isEmpty ? nil : .array(report.windows.map { window($0, now: now) })),
            ("money", report.money.isEmpty ? nil : .array(report.money.map(money))),
        ])
    }

    static func window(_ window: ServiceWindow, now: Date) -> ServiceJSON {
        let expected = ServicePace.expectedFraction(window, now: now)
        let pace = ServicePace.pace(used: window.used, expectedFraction: expected)
        let left = 100 - window.used
        let ttr = ServicePace.timeToReset(window.resetsAt, now: now)
        return .object([
            ("id", .string(window.id)),
            ("label", window.label.map(ServiceJSON.string)),
            ("group", window.group.map(ServiceJSON.string)),
            ("used", .int(Int(window.used.rounded()))),
            ("left", .int(Int(left.rounded()))),
            ("resets", window.resetsAt.map { .int(unix($0)) }),
            ("ttr", ttr.map(ServiceJSON.int)),
            ("rate", ServicePace.rate(left: left, ttr: ttr).map { .decimal($0, places: 2) }),
            ("expected", expected.map { .int(Int(($0 * 100).rounded())) }),
            ("pace", pace.map { .decimal($0, places: 2) }),
            ("out", ServicePace.runsOutIn(used: window.used, pace: pace, expectedFraction: expected, duration: window.duration)
                .map(ServiceJSON.int)),
        ])
    }

    static func money(_ money: ServiceMoney) -> ServiceJSON {
        .object([
            ("id", .string(money.id)),
            ("left", money.left.map(amount)),
            ("used", money.used.map(amount)),
            ("limit", money.limit.map(amount)),
            ("cur", money.currency.map(ServiceJSON.string)),
            ("resets", money.resetsAt.map { .int(unix($0)) }),
        ])
    }

    static func availabilityJSON(_ availability: ServicePace.Availability) -> ServiceJSON {
        .object([
            ("now", .int(availability.now)),
            ("bind", .string(availability.bind)),
            ("free", availability.free.map(ServiceJSON.int)),
            ("pace", availability.pace.map { .decimal($0, places: 2) }),
            ("slack", .int(availability.slack)),
        ])
    }

    // MARK: Rows

    static func rankRow(_ row: ServicePace.RankRow) -> ServiceJSON {
        let a = row.availability
        return .array([
            .string(row.id),
            .int(a.now),
            .int(a.slack),
            a.pace.map { .decimal($0, places: 2) } ?? .null,
            a.free.map(ServiceJSON.int) ?? .null,
            .string(a.bind),
        ])
    }

    static func paidRow(_ row: ServicePace.PaidRow) -> ServiceJSON {
        .array([.string(row.id), amount(row.amount), row.currency.map(ServiceJSON.string) ?? .null])
    }

    // MARK: Helpers

    static func amount(_ value: Decimal) -> ServiceJSON {
        .decimal(value.serviceDouble, places: 2)
    }

    static func unix(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970.rounded())
    }
}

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

    /// The sub_based providers only, ranked (MCP `get_sub_usage`). Their money is the plan's own.
    static func sub(_ reports: [ServiceProviderReport], now: Date) -> ServiceJSON {
        let subs = reports.filter { $0.billing == .sub }
        return .object([
            ("v", .int(schemaVersion)),
            ("at", .int(unix(now))),
            ("billing", .string(ServiceBilling.sub.rawValue)),
            ("rankKeys", .array(rankKeys.map(ServiceJSON.string))),
            ("rank", .array(ServicePace.rank(subs, now: now).map(rankRow))),
            ("providers", .object(subs.map { ServiceJSON.Member(key: $0.id, value: provider($0, now: now)) })),
        ])
    }

    /// The payg_based providers only, richest first (MCP `get_payg_usage`).
    static func payg(_ reports: [ServiceProviderReport], now: Date) -> ServiceJSON {
        let paygs = reports.filter { $0.billing == .payg }
        return .object([
            ("v", .int(schemaVersion)),
            ("at", .int(unix(now))),
            ("billing", .string(ServiceBilling.payg.rawValue)),
            ("paidKeys", .array(paidKeys.map(ServiceJSON.string))),
            ("paid", .array(ServicePace.paid(paygs).map(paidRow))),
            ("providers", .object(paygs.map { ServiceJSON.Member(key: $0.id, value: provider($0, now: now)) })),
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
            ("billing", .string(report.billing.rawValue)),
            ("plan", report.plan.map(ServiceJSON.string)),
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
            ("over", ServicePace.isOver(used: window.used, expectedFraction: expected) ? .bool(true) : nil),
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
            ("over", availability.over.isEmpty ? nil : .array(availability.over.map(ServiceJSON.string))),
        ])
    }

    // MARK: Pace (MCP `get_pace`)

    static let paceKeys = ["id", "window", "used", "expected", "pace", "out", "ttr"]

    nonisolated struct PaceRow: Sendable, Equatable {
        var id: String
        var window: String
        var used: Double
        var expected: Double
        var pace: Double?
        var out: Int?
        var ttr: Int?
    }

    /// Over-use and under-use only (user request 2026-12-08): every sub_based window with a white
    /// line, split by which side of the line its bar is on. Over = used above expected, fastest first;
    /// under = below, most room first. A bar exactly on the line is neither. A window is listed under
    /// only when every longer marked window of the same plan is under too (user request 2026-12-10:
    /// a week with room inside an over-used month has no real room; the month's row shows why).
    /// MCP `get_weekly_pace` / `GET /v1/status/pace/weekly` (user request 2026-12-08: "just the pace"):
    /// sub_based 7-day windows only — told by their length, so `7d`, `7d_opus`, `model_7d` and Google AI's
    /// weekly buckets all count — as `{"over":{key:pace},"under":{key:pace}}`, nothing else. The key is
    /// the provider id when it has one weekly window, `provider/window` when it has several.
    ///
    /// Plans that also meter a longer window (OpenCode Go's month, Alibaba's month under its virtual
    /// week) are judged on both (user request 2026-12-10): a week is "under" only when every longer
    /// marked window is under too, "over" when either is over, and the figure is the higher pace —
    /// the limit that will bind first. A week on track inside an over-used month still runs out.
    static func weeklyPace(_ reports: [ServiceProviderReport], now: Date) -> ServiceJSON {
        var over: [(String, Double)] = []
        var under: [(String, Double)] = []
        for report in reports where report.billing == .sub && report.state == .connected {
            let week = ServiceExportSupport.sevenDays
            let weekly = report.windows.filter { $0.duration == week }
            for window in weekly {
                guard let own = paceState(window, now: now) else { continue }
                let states = [own] + longerStates(than: window, in: report, now: now)
                let key = weekly.count == 1 ? report.id : "\(report.id)/\(window.id)"
                let pace = states.map(\.pace).max() ?? own.pace
                if states.contains(where: \.over) {
                    over.append((key, pace))
                } else if states.allSatisfy(\.under) {
                    under.append((key, pace))
                }
            }
        }
        over.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        under.sort { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        let members: ([(String, Double)]) -> ServiceJSON = { rows in
            .object(rows.map { ServiceJSON.Member(key: $0.0, value: .decimal($0.1, places: 2)) })
        }
        return .object([("over", members(over)), ("under", members(under))])
    }

    /// The pace states of the provider's marked windows longer than `window` (its week for a 5-hour
    /// window, its month for a week).
    private static func longerStates(than window: ServiceWindow, in report: ServiceProviderReport, now: Date)
        -> [(over: Bool, under: Bool, pace: Double)] {
        guard let length = window.duration else { return [] }
        return report.windows.filter { ($0.duration ?? 0) > length }.compactMap { paceState($0, now: now) }
    }

    /// One marked window's side of the line and its pace; nil without a marker or a pace.
    private static func paceState(_ window: ServiceWindow, now: Date) -> (over: Bool, under: Bool, pace: Double)? {
        guard let fraction = ServicePace.expectedFraction(window, now: now),
              let pace = ServicePace.pace(used: window.used, expectedFraction: fraction) else { return nil }
        return (ServicePace.isOver(used: window.used, expectedFraction: fraction), window.used < fraction * 100, pace)
    }

    static func pace(_ reports: [ServiceProviderReport], now: Date) -> ServiceJSON {
        var over: [PaceRow] = []
        var under: [PaceRow] = []
        for report in reports where report.billing == .sub && report.state == .connected {
            for window in report.windows {
                guard let fraction = ServicePace.expectedFraction(window, now: now) else { continue }
                // Room in a window is only real when every longer window of the plan has room too.
                let longerUnder = longerStates(than: window, in: report, now: now).allSatisfy(\.under)
                let expected = fraction * 100
                let pace = ServicePace.pace(used: window.used, expectedFraction: fraction)
                let row = PaceRow(
                    id: report.id, window: window.id, used: window.used, expected: expected, pace: pace,
                    out: ServicePace.runsOutIn(used: window.used, pace: pace, expectedFraction: fraction, duration: window.duration),
                    ttr: ServicePace.timeToReset(window.resetsAt, now: now)
                )
                if window.used > expected { over.append(row) } else if window.used < expected, longerUnder { under.append(row) }
            }
        }
        let gap: (PaceRow) -> Double = { $0.used - $0.expected }
        over.sort { gap($0) != gap($1) ? gap($0) > gap($1) : ($0.id, $0.window) < ($1.id, $1.window) }
        under.sort { gap($0) != gap($1) ? gap($0) < gap($1) : ($0.id, $0.window) < ($1.id, $1.window) }
        return .object([
            ("v", .int(schemaVersion)),
            ("at", .int(unix(now))),
            ("billing", .string(ServiceBilling.sub.rawValue)),
            ("paceKeys", .array(paceKeys.map(ServiceJSON.string))),
            ("over", .array(over.map(paceRow))),
            ("under", .array(under.map(paceRow))),
        ])
    }

    static func paceRow(_ row: PaceRow) -> ServiceJSON {
        .array([
            .string(row.id),
            .string(row.window),
            .int(Int(row.used.rounded())),
            .int(Int(row.expected.rounded())),
            row.pace.map { .decimal($0, places: 2) } ?? .null,
            row.out.map(ServiceJSON.int) ?? .null,
            row.ttr.map(ServiceJSON.int) ?? .null,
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

import Foundation

/// The white pace marker as numbers, and the availability estimator built on it (plan §6b/§6c,
/// user request 2026-12-08). Pure functions of the window values and `now`, so every figure is
/// testable and the JSON can never disagree with the white line: `elapsed` is
/// `UsageWindowKind.elapsedFraction`'s arithmetic, repeated here because that type is main-actor bound.
///
/// No provider reports token counts, so availability is in the providers' native units — % of a
/// quota, money — plus time. A % of a 5-hour window and a % of a weekly one are different sizes,
/// so they are never added: the estimator works on the **binding window**, the one that runs out first.
nonisolated enum ServicePace {
    /// Early in a window the ratio is large, and it is still right: a bar past the white line is
    /// over-used however little of the window has gone (user rule 2026-12-08 — a 5% guard used to
    /// hide MiniMax's weekly window 6 hours after its reset, read by an agent as "barely used").
    static let paceCap: Double = 99.99

    /// How far through the window we are, 0…1 — where the white marker sits.
    static func elapsed(resetsAt: Date?, duration: TimeInterval?, now: Date) -> Double? {
        guard let resetsAt, let duration, duration > 0 else { return nil }
        let elapsed = (duration - resetsAt.timeIntervalSince(now)) / duration
        guard elapsed.isFinite else { return nil }
        return min(max(elapsed, 0), 1)
    }

    /// The marker's position for a window the dropdown draws it on; `nil` elsewhere.
    static func expectedFraction(_ window: ServiceWindow, now: Date) -> Double? {
        guard window.marker else { return nil }
        return elapsed(resetsAt: window.resetsAt, duration: window.duration, now: now)
    }

    /// `used % ÷ expected %`: 1.00 on the line, below it room, above it ahead. Given from the first
    /// minute of a window; with the marker still at 0, any use is the cap and none is `nil`.
    /// Exhausted windows give `100 / expected` (≥ 1), which also says how early they ran out. Capped at 99.99.
    static func pace(used: Double, expectedFraction: Double?) -> Double? {
        guard let expectedFraction else { return nil }
        let expected = expectedFraction * 100
        let used = min(max(used, 0), 100)
        guard expected > 0 else { return used > 0 ? paceCap : nil }
        return min(used / expected, paceCap)
    }

    /// True when the bar is past the white line: the window is over-used.
    static func isOver(used: Double, expectedFraction: Double?) -> Bool {
        guard let expectedFraction else { return false }
        return used > expectedFraction * 100
    }

    /// Whole seconds to reset; `nil` without a reset.
    static func timeToReset(_ resetsAt: Date?, now: Date) -> Int? {
        guard let resetsAt else { return nil }
        return max(0, Int(resetsAt.timeIntervalSince(now).rounded()))
    }

    /// % per hour that can still be spent and land exactly at 100% at reset.
    static func rate(left: Double, ttr: Int?) -> Double? {
        guard let ttr, ttr > 0 else { return nil }
        return left / (Double(ttr) / 3600)
    }

    /// Seconds until 100% at the current rate, only when ahead of the line (`pace > 1`).
    static func runsOutIn(used: Double, pace: Double?, expectedFraction: Double?, duration: TimeInterval?) -> Int? {
        guard let pace, pace > 1, let expectedFraction, let duration else { return nil }
        if used >= 100 { return 0 }
        let elapsedSeconds = expectedFraction * duration
        guard elapsedSeconds > 0, used > 0 else { return nil }
        let perSecond = used / elapsedSeconds
        return Int(((100 - used) / perSecond).rounded())
    }

    // MARK: Availability

    nonisolated struct Availability: Sendable, Equatable {
        /// % usable right now: the smallest `left` across the windows.
        var now: Int
        /// The window that sets `now`.
        var bind: String
        /// Seconds until `bind` resets.
        var free: Int?
        /// The highest window pace: the fastest-burning window.
        var pace: Double?
        /// % projected to go unused at reset, `min(100 − pace × 100)`; windows without a pace count as `left`.
        var slack: Int
        /// Ids of the windows past their white line.
        var over: [String] = []
    }

    static func availability(_ windows: [ServiceWindow], now: Date) -> Availability? {
        guard !windows.isEmpty else { return nil }
        var tightest: (left: Double, window: ServiceWindow)?
        var highestPace: Double?
        var slack = Double.infinity
        var over: [String] = []
        for window in windows {
            let left = 100 - window.used
            if tightest == nil || left < tightest!.left
                || (left == tightest!.left && sooner(window.resetsAt, than: tightest!.window.resetsAt)) {
                tightest = (left, window)
            }
            let expected = expectedFraction(window, now: now)
            let pace = pace(used: window.used, expectedFraction: expected)
            if let pace { highestPace = max(highestPace ?? 0, pace) }
            slack = min(slack, pace.map { 100 - $0 * 100 } ?? left)
            if isOver(used: window.used, expectedFraction: expected) { over.append(window.id) }
        }
        guard let tightest else { return nil }
        return Availability(
            now: Int(tightest.left.rounded()),
            bind: tightest.window.id,
            free: timeToReset(tightest.window.resetsAt, now: now),
            pace: highestPace,
            slack: Int(max(slack, -paceCap * 100).rounded()),
            over: over
        )
    }

    private static func sooner(_ lhs: Date?, than rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case let (l?, r?): l < r
        case (.some, nil): true
        default: false
        }
    }

    // MARK: Requests

    /// How many requests a plan can take now, from where its bars stand against their white lines
    /// (user rule 2026-12-10): `NONE` more than 8 hours ahead of a line, `SOME` within 8 hours of
    /// one, `ANY` more than 8 hours behind every one — weekly and monthly windows only. A used-up
    /// window of any length is `NONE`, since nothing can be sent.
    nonisolated enum Requests: String, Sendable {
        case plenty = "ANY"
        case few = "SOME"
        case zero = "NONE"

        var severity: Int {
            switch self {
            case .plenty: 0
            case .few: 1
            case .zero: 2
            }
        }
    }

    /// "Near the white line" is within 8 hours of it, either side (user rule 2026-12-10): a bar past
    /// where its line will be in 8 hours is `NONE`, one short of where it was 8 hours ago is `ANY`.
    static let requestsLead: TimeInterval = 8 * 3600

    /// Only weekly and monthly windows are judged against their line (user rule 2026-12-10).
    static let requestsShortestWindow: TimeInterval = 7 * 86_400

    /// The plan's word: its worst window's. 5-hour windows and windows without a white line are not
    /// judged against a line, so they only count once used up; a plan with no verdict at all gives `nil`.
    static func requests(_ windows: [ServiceWindow], now: Date) -> Requests? {
        var worst: Requests?
        for window in windows {
            let word: Requests
            if Int((100 - window.used).rounded()) == 0 {
                word = .zero
            } else if let duration = window.duration, duration >= requestsShortestWindow,
                      let fraction = expectedFraction(window, now: now) {
                // Bar and line as time into the window. The 16-hour band sits 8 hours either side of
                // the line and stays whole inside the window: the first 16 hours at its start, the
                // last 16 at its end (user rule 2026-12-10: "in extremes use 16h").
                let line = fraction * duration
                let bar = window.used / 100 * duration
                let lower = min(max(line - requestsLead, 0), duration - 2 * requestsLead)
                if bar > lower + 2 * requestsLead {
                    word = .zero
                } else {
                    // Nothing used is never "near the line", even while the band starts at 0.
                    word = bar < lower || window.used <= 0 ? .plenty : .few
                }
            } else {
                continue
            }
            if word.severity > (worst?.severity ?? -1) { worst = word }
        }
        return worst
    }

    // MARK: Ranking

    nonisolated struct RankRow: Sendable, Equatable {
        var id: String
        var availability: Availability
    }

    nonisolated struct PaidRow: Sendable, Equatable {
        var id: String
        var amount: Decimal
        var currency: String?
    }

    /// Connected quota providers in recommended order: capacity first, then the most quota that
    /// would otherwise go unused, then the most left now; the id breaks ties so the order is stable.
    static func rank(_ reports: [ServiceProviderReport], now: Date) -> [RankRow] {
        reports
            .filter { $0.state == .connected && !$0.paid }
            .compactMap { report in availability(report.windows, now: now).map { RankRow(id: report.id, availability: $0) } }
            .sorted { lhs, rhs in
                let l = lhs.availability, r = rhs.availability
                if (l.now > 0) != (r.now > 0) { return l.now > 0 }
                if l.slack != r.slack { return l.slack > r.slack }
                if l.now != r.now { return l.now > r.now }
                return lhs.id < rhs.id
            }
    }

    /// Connected pay-as-you-go providers by spendable money, most first.
    static func paid(_ reports: [ServiceProviderReport]) -> [PaidRow] {
        reports
            .filter { $0.state == .connected && $0.paid }
            .compactMap { report in
                report.money.first { $0.left != nil }.map {
                    PaidRow(id: report.id, amount: $0.left!, currency: $0.currency)
                }
            }
            .sorted { $0.amount != $1.amount ? $0.amount > $1.amount : $0.id < $1.id }
    }
}

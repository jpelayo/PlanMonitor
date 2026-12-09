import Foundation

/// Where the virtual week starts: the monthly counter's value at the week's start, as near as the
/// app saw it, plus the last reading so the next week can start from it. Persisted per install.
nonisolated struct AlibabaWeekBaseline: Codable, Equatable, Sendable {
    var monthResetsAt: Date
    var weekStart: Date
    /// The monthly used fraction (0–1) at the week's start.
    var baseline: Double
    var lastUsed: Double
    var lastAt: Date
}

/// A weekly gauge carved out of the monthly Token Plan window (user request, 2026-12-09: "monthly
/// is too small to see"). Alibaba reports no week; this one is ours and says so in its title.
///
/// - Weeks are cut backward from the reset, 7 days each, so the last one ends with the month.
///   The month is one calendar month back from the reset (UTC+8); its first 0–3 days form a short
///   head week. A plan's first period can start before that (the user's, 2026-12-10, resets on
///   11 Jan with today before 11 Dec): those days get ordinary 7-day weeks too.
/// - A week's quota is what the month has left when the week starts, spread evenly over the time
///   left to the reset: `(1 - baseline) × weekLength / (reset - weekStart)`. So the two markers
///   agree: a week spent exactly on its line lands the month exactly at 100% at the reset, an
///   under-used month gives the next weeks more room and an over-used one less (2026-12-10, user
///   request: the pace must make sense at both levels). It needs no period start, so it also works
///   in a first period longer than a month.
/// - Its use is the monthly fraction gained since the week began. The start value is the last
///   reading before the week (or 0 in the month's first week); with none, the week's first reading
///   — so a fresh install starts the week at 0%.
nonisolated enum AlibabaVirtualWeek {
    static let day: TimeInterval = 86_400
    /// Two dates naming the same boundary (the gateway's reset could drift by seconds).
    private static let tolerance: TimeInterval = 3600

    struct Span: Equatable {
        var monthStart: Date
        var monthEnd: Date
        var start: Date
        var end: Date
        var days: Int { Int(((end.timeIntervalSince(start)) / AlibabaVirtualWeek.day).rounded()) }
        /// The week's share of what the month has left at its start (`remaining`, a fraction).
        func share(remaining: Double) -> Double {
            let left = monthEnd.timeIntervalSince(start)
            guard left > 0 else { return 0 }
            return max(remaining, 0) * end.timeIntervalSince(start) / left
        }
    }

    /// The monthly window a virtual week is made from: only when the plan has no real weekly one.
    static func source(in usage: AlibabaUsage) -> AlibabaWindow? {
        guard !usage.windows.contains(where: \.isWeekly) else { return nil }
        return usage.windows.first(where: \.isMonthly)
    }

    static func span(month: AlibabaWindow, at now: Date) -> Span? {
        guard let end = month.resetsAt, let duration = month.duration, duration > 0, now < end else { return nil }
        let start = end.addingTimeInterval(-duration)
        // Whole weeks between now's week end and the reset: now lies in [weekEnd - 7d, weekEnd).
        let weeksAfter = (end.timeIntervalSince(now) / (7 * day)).rounded(.up) - 1
        let weekEnd = end.addingTimeInterval(-weeksAfter * 7 * day)
        var weekStart = weekEnd.addingTimeInterval(-7 * day)
        if weekStart < start, now >= start { weekStart = start }
        return Span(monthStart: start, monthEnd: end, start: weekStart, end: weekEnd)
    }

    /// The stored baseline moved to the reading `used` (monthly fraction) taken at `now`.
    static func advance(_ stored: AlibabaWeekBaseline?, month: AlibabaWindow, at now: Date) -> AlibabaWeekBaseline? {
        guard let span = span(month: month, at: now) else { return nil }
        let used = month.usedFraction
        let sameMonth = stored.map { same($0.monthResetsAt, span.monthEnd) } ?? false
        let baseline: Double
        if let stored, sameMonth, same(stored.weekStart, span.start) {
            baseline = stored.baseline
        } else if same(span.start, span.monthStart) {
            baseline = 0
        } else if let stored, sameMonth, stored.lastAt < span.start {
            baseline = stored.lastUsed
        } else {
            baseline = used
        }
        return AlibabaWeekBaseline(
            monthResetsAt: span.monthEnd,
            weekStart: span.start,
            baseline: min(baseline, used),
            lastUsed: used,
            lastAt: now
        )
    }

    /// The virtual week as a window, or nil when the baseline is not this week's.
    static func window(month: AlibabaWindow, baseline: AlibabaWeekBaseline, at now: Date) -> AlibabaWindow? {
        guard let span = span(month: month, at: now),
              same(baseline.monthResetsAt, span.monthEnd),
              same(baseline.weekStart, span.start) else { return nil }
        let gained = max(month.usedFraction - baseline.baseline, 0)
        let share = span.share(remaining: 1 - baseline.baseline)
        return AlibabaWindow(
            key: "virtualWeek",
            count: span.days,
            unit: .day,
            // A month already used up at the week's start leaves the week nothing: exhausted.
            usedFraction: share > 0 ? gained / share : 1,
            resetsAt: span.end,
            usedCredits: month.totalCredits.map { gained * $0 },
            totalCredits: month.totalCredits.map { $0 * share },
            virtualDays: span.days
        )
    }

    private static func same(_ a: Date, _ b: Date) -> Bool {
        abs(a.timeIntervalSince(b)) < tolerance
    }
}

/// The baseline in the defaults, beside the snapshot.
struct AlibabaWeekBaselineStore {
    static let key = "alibaba.virtualWeek.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AlibabaWeekBaseline? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(AlibabaWeekBaseline.self, from: data)
    }

    func save(_ baseline: AlibabaWeekBaseline?) {
        guard let baseline, let data = try? JSONEncoder().encode(baseline) else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(data, forKey: Self.key)
    }
}

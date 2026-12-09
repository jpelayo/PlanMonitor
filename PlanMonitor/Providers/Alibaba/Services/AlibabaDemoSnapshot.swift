import Foundation

/// Deterministic figures for reviewer mode: a personal Token Plan's monthly window, part-used.
nonisolated enum AlibabaDemoSnapshot {
    static func usage(now: Date) -> AlibabaUsage {
        AlibabaUsage(windows: [
            AlibabaWindow(
                key: "per1Month",
                count: 1,
                unit: .month,
                usedFraction: 1247.57 / 80000,
                resetsAt: now.addingTimeInterval(12 * 86_400),
                usedCredits: 1247.57,
                totalCredits: 80000
            )
        ])
    }

    /// The demo's virtual week: about 40% of this week's share used.
    static func virtualWeek(usage: AlibabaUsage, now: Date) -> AlibabaWindow? {
        guard let month = AlibabaVirtualWeek.source(in: usage),
              let span = AlibabaVirtualWeek.span(month: month, at: now) else { return nil }
        let baseline = AlibabaWeekBaseline(
            monthResetsAt: span.monthEnd,
            weekStart: span.start,
            baseline: max(month.usedFraction - 0.4 * span.share(remaining: 1 - month.usedFraction), 0),
            lastUsed: month.usedFraction,
            lastAt: now
        )
        return AlibabaVirtualWeek.window(month: month, baseline: baseline, at: now)
    }
}

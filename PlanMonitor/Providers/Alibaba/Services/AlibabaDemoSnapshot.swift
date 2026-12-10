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
}

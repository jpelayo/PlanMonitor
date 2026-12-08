import Foundation

/// Deterministic App Review data: the `general` pool mid-cycle, resets placed relative to `now`
/// (five hours from first use; seven days from first use), so the countdowns read sensibly
/// whenever the demo runs. `MiniMaxDemoTests` holds the dropdown to it.
nonisolated enum MiniMaxDemoSnapshot {
    static func snapshot(now: Date = Date()) -> MiniMaxSnapshot {
        MiniMaxSnapshot(
            usage: MiniMaxUsage(models: [
                MiniMaxModelUsage(
                    name: MiniMaxUsage.generalModel,
                    fiveHour: MiniMaxWindow(usedPercent: 27, resetsAt: now.addingTimeInterval(3 * 3600 + 10 * 60)),
                    weekly: MiniMaxWindow(usedPercent: 44, resetsAt: now.addingTimeInterval(4 * 24 * 3600 + 6 * 3600))
                )
            ]),
            fetchedAt: now
        )
    }

    static let keyPrefix = "sk-cp-…0000"
}

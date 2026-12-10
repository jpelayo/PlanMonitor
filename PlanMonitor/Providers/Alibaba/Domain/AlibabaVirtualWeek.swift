import Foundation

/// The virtual week: the monthly gauge, **zoomed** (user spec, 2026-12-10: "zoom to try to get the
/// white line and the use line inside the gauge with min 7 days max 14 days of zooming, has no week
/// %, just month %, so the gauge shows it + one day on each side").
///
/// It has no quota, no percentage and no reset of its own. Everything is in days of the month, from
/// its start (one calendar month back from the reset, UTC+8):
/// - white line `L` = days elapsed, 0…D — the month bar's white line;
/// - use line `U` = used fraction × D — where the month bar's fill ends.
///
/// The window is whole days: `floor(min(L, U)) − 1` … `ceil(max(L, U)) + 1`, widened evenly to 7
/// days (the odd day on the right), capped at 14 around the white line (extending toward the use
/// line), and shifted to lie inside the month. The bar draws both lines in that window; the figure
/// printed is the month's used %.
nonisolated struct AlibabaVirtualWeek: Equatable, Sendable {
    static let minDays = 7
    static let maxDays = 14
    static let day: TimeInterval = 86_400

    /// The month's used share within the window, 0…1.
    var fill: Double
    /// The month's white line within the window, 0…1.
    var marker: Double
    /// The window's first and last day of the month (day 0 is the month's start).
    var from: Int
    var to: Int
    /// The month's own figure: the one printed, and the severity colour's input.
    var monthPercent: Double
    var monthExhausted: Bool

    var days: Int { to - from }

    /// Only for a plan with a monthly window that has a reset and no real weekly window.
    static func make(usage: AlibabaUsage, now: Date) -> AlibabaVirtualWeek? {
        guard !usage.windows.contains(where: \.isWeekly),
              let month = usage.windows.first(where: \.isMonthly),
              let resetsAt = month.resetsAt,
              let duration = month.duration, duration > 0 else { return nil }
        let monthDays = Int((duration / day).rounded())
        guard monthDays >= minDays else { return nil }
        let start = resetsAt.addingTimeInterval(-duration)
        let elapsed = min(max(now.timeIntervalSince(start) / day, 0), Double(monthDays))
        let used = min(max(month.usedFraction, 0), 1) * Double(monthDays)
        let (from, to) = window(whiteLine: elapsed, useLine: used, monthDays: monthDays)
        let width = Double(to - from)
        return AlibabaVirtualWeek(
            fill: min(max((used - Double(from)) / width, 0), 1),
            marker: min(max((elapsed - Double(from)) / width, 0), 1),
            from: from,
            to: to,
            monthPercent: month.effectivePercent,
            monthExhausted: month.isExhausted
        )
    }

    /// The zoom window in whole days of the month, `from < to`, 7…14 days long, inside 0…monthDays.
    static func window(whiteLine: Double, useLine: Double, monthDays: Int) -> (Int, Int) {
        var from = Int(min(whiteLine, useLine).rounded(.down)) - 1
        var to = Int(max(whiteLine, useLine).rounded(.up)) + 1
        if to - from < minDays {
            let extra = minDays - (to - from)
            from -= extra / 2
            to += extra - extra / 2
        } else if to - from > maxDays {
            // Keep the white line in view; the bar then reads empty (use far behind) or full (far ahead).
            if useLine > whiteLine {
                from = Int(whiteLine.rounded(.down)) - 1
                to = from + maxDays
            } else {
                to = Int(whiteLine.rounded(.up)) + 1
                from = to - maxDays
            }
        }
        if from < 0 {
            to -= from
            from = 0
        }
        if to > monthDays {
            from -= to - monthDays
            to = monthDays
        }
        return (max(from, 0), to)
    }
}

import Foundation

/// One Token Plan window, from the gateway's `per<N><Unit>…` fields — the set `bl usage token-plan`
/// itself parses. A personal plan has one, `per1Month`; team plans add 5-hour and weekly ones.
nonisolated struct AlibabaWindow: Codable, Equatable, Sendable, Identifiable {
    nonisolated enum Unit: String, Codable, Sendable {
        case hour = "Hour"
        case day = "Day"
        case week = "Week"
        case month = "Month"
    }

    /// The field stem, e.g. `per1Month`.
    var key: String
    var count: Int
    var unit: Unit
    /// 0–1, as the gateway reports it (a fraction, not a percentage).
    var usedFraction: Double
    var resetsAt: Date?
    var usedCredits: Double?
    var totalCredits: Double?
    /// Monthly window only: where the period starts, as `AlibabaPeriodStore` decided it (a plan's
    /// first period is longer than a calendar month). Never in a reply; nil means the calendar month.
    var periodStart: Date? = nil

    var id: String { key }

    var usedPercent: Double { min(max(usedFraction, 0), 1) * 100 }
    var isExhausted: Bool { usedFraction >= 1 }
    /// What the menu bar and the severity read: an exhausted window is a full one.
    var effectivePercent: Double { isExhausted ? 100 : usedPercent }

    var isFiveHour: Bool { unit == .hour && count == 5 }
    var isWeekly: Bool { (unit == .week && count == 1) || (unit == .day && count == 7) }
    var isMonthly: Bool { unit == .month && count == 1 }

    /// Seconds a unit covers, for sorting and for the fixed-length windows.
    private var nominalSeconds: TimeInterval {
        let base: TimeInterval
        switch unit {
        case .hour: base = 3600
        case .day: base = 86_400
        case .week: base = 7 * 86_400
        case .month: base = 30 * 86_400
        }
        return base * TimeInterval(count)
    }

    var sortLength: TimeInterval { nominalSeconds }

    /// The window's length, which with `resetsAt` places the pace marker. Months run from
    /// `periodStart` when it is set, else one calendar month back from the reset in Alibaba's zone
    /// (UTC+8, where the reset falls at midnight).
    var duration: TimeInterval? {
        switch unit {
        case .hour, .day, .week:
            return nominalSeconds
        case .month:
            guard let resetsAt else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = AlibabaUsage.resetZone
            if let periodStart, periodStart < resetsAt { return resetsAt.timeIntervalSince(periodStart) }
            guard let start = calendar.date(byAdding: .month, value: -count, to: resetsAt) else { return nil }
            return resetsAt.timeIntervalSince(start)
        }
    }

    /// One segment per day for the weekly and monthly bars; `nil` draws the plain bar.
    var segments: Int? {
        if isWeekly { return 7 }
        if isMonthly, let duration { return Int((duration / 86_400).rounded()) }
        return nil
    }

    /// The Service id: `5h`, `7d`, `month`, else `<N><unit>`.
    var serviceID: String {
        if isFiveHour { return "5h" }
        if isWeekly { return "7d" }
        if isMonthly { return "month" }
        return "\(count)\(unit.rawValue.lowercased())"
    }

    /// The card title.
    var title: String {
        if isFiveHour { return String(localized: "5-hour limit") }
        if isWeekly { return String(localized: "Weekly limit") }
        if isMonthly { return String(localized: "Monthly limit") }
        return "\(count) \(unit.rawValue.lowercased())"
    }

    /// "1247.57 / 80000", or nil without both counts. Dot decimal, no separator, at most two
    /// decimals, never through the locale.
    var creditsText: String? {
        guard let usedCredits, let totalCredits else { return nil }
        return "\(Self.plain(usedCredits)) / \(Self.plain(totalCredits))"
    }

    static func plain(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}

/// The plan's windows, shortest first. Empty means no figures.
nonisolated struct AlibabaUsage: Codable, Equatable, Sendable {
    var windows: [AlibabaWindow]

    static let empty = AlibabaUsage(windows: [])
    static let resetZone = TimeZone(secondsFromGMT: 8 * 3600)!

    init(windows: [AlibabaWindow]) {
        self.windows = windows.sorted { $0.sortLength < $1.sortLength }
    }

    var isEmpty: Bool { windows.isEmpty }

    /// The tightest window, as a used fraction for the severity enum.
    var worstUsedFraction: Double? {
        windows.map(\.effectivePercent).max().map { $0 / 100 }
    }

    /// The window the menu bar reads: the most used (today the only one, the monthly).
    var menuBarWindow: AlibabaWindow? {
        windows.max { $0.effectivePercent < $1.effectivePercent }
    }
}

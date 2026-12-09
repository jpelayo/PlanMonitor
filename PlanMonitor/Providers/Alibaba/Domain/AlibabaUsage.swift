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
    /// Set only on the virtual week (`AlibabaVirtualWeek`): its length in days. Never in a reply.
    var virtualDays: Int? = nil

    var id: String { key }
    var isVirtual: Bool { virtualDays != nil }

    var usedPercent: Double { min(max(usedFraction, 0), 1) * 100 }
    var isExhausted: Bool { usedFraction >= 1 }
    /// What the menu bar and the severity read: an exhausted window is a full one.
    var effectivePercent: Double { isExhausted ? 100 : usedPercent }

    var isFiveHour: Bool { unit == .hour && count == 5 }
    var isWeekly: Bool { !isVirtual && ((unit == .week && count == 1) || (unit == .day && count == 7)) }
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

    /// The window's length, which with `resetsAt` places the pace marker. Months are calendar
    /// months back from the reset in Alibaba's zone (UTC+8, where the reset falls at midnight).
    var duration: TimeInterval? {
        switch unit {
        case .hour, .day, .week:
            return nominalSeconds
        case .month:
            guard let resetsAt else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = AlibabaUsage.resetZone
            guard let start = calendar.date(byAdding: .month, value: -count, to: resetsAt) else { return nil }
            return resetsAt.timeIntervalSince(start)
        }
    }

    /// The length the white marker uses, or nil when there is no honest marker: a plan's first period
    /// can run longer than a month (the user's, 2026-12-10: reset 11 Jan, today before 11 Dec), and
    /// before the calendar month starts its real start is unknown — a marker pinned at 0 would read
    /// as "over-used" (pace 99.99) for any use at all.
    func markerDuration(at now: Date) -> TimeInterval? {
        guard let duration else { return nil }
        if isMonthly, let resetsAt, now < resetsAt.addingTimeInterval(-duration) { return nil }
        return duration
    }

    /// One segment per day for the weekly and monthly bars; `nil` draws the plain bar.
    var segments: Int? {
        if let virtualDays { return virtualDays }
        if isWeekly { return 7 }
        if isMonthly, let duration { return Int((duration / 86_400).rounded()) }
        return nil
    }

    /// The Service id: `5h`, `7d`, `month`, `virtual_week`, else `<N><unit>`.
    var serviceID: String {
        if isVirtual { return "virtual_week" }
        if isFiveHour { return "5h" }
        if isWeekly { return "7d" }
        if isMonthly { return "month" }
        return "\(count)\(unit.rawValue.lowercased())"
    }

    /// The card title.
    var title: String {
        if isVirtual { return String(localized: "Virtual weekly limit") }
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

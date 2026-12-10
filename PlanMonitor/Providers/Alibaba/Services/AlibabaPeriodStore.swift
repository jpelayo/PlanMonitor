import Foundation

/// When the plan's current period started. Alibaba reports only its end (`per1MonthResetTime`), so
/// the start follows Alibaba Cloud's subscription rule (help center, checked 2026-12-10):
/// - a one-month subscription bought at any time on day D ends at 00:00 (UTC+8) of the day after
///   D + 1 month — bought 20 Nov 15:20, it ends 21 Dec 00:00. So a plan's **first** period runs from
///   the purchase, on the day `(reset − 1 day) − 1 month`, to the reset: a month plus what was left
///   of the purchase day;
/// - a renewal moves the end to the same day of the next month, so **every later** period is
///   exactly one calendar month back from its reset.
///
/// The reply does not say which one it is. A reading taken before `reset − 1 month` proves a first
/// period (a renewed plan would still carry the previous reset then); its start is taken as the
/// start of the purchase day, at most a day early. That fact is kept per reset, since the proof is
/// gone once the calendar month begins. With no proof, the calendar month stands.
nonisolated struct AlibabaPeriodRecord: Codable, Equatable, Sendable {
    var resetsAt: Date
    var start: Date
}

nonisolated enum AlibabaPeriod {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = AlibabaUsage.resetZone
        return calendar
    }

    /// One calendar month back from the reset: a renewed period's start.
    static func calendarStart(before reset: Date) -> Date {
        calendar.date(byAdding: .month, value: -1, to: reset) ?? reset.addingTimeInterval(-30 * 86_400)
    }

    /// 00:00 (UTC+8) of the day the plan was bought: `(reset − 1 day) − 1 month`.
    static func purchaseDayStart(before reset: Date) -> Date {
        let lastDay = reset.addingTimeInterval(-86_400)
        return calendar.date(byAdding: .month, value: -1, to: lastDay) ?? lastDay.addingTimeInterval(-30 * 86_400)
    }

    /// The period for a reading with this reset taken at `now`; `known` is what was decided before.
    static func resolve(reset: Date, now: Date, known: AlibabaPeriodRecord?) -> AlibabaPeriodRecord {
        if let known, abs(known.resetsAt.timeIntervalSince(reset)) < 3600 { return known }
        let monthStart = calendarStart(before: reset)
        let start = now < monthStart ? purchaseDayStart(before: reset) : monthStart
        return AlibabaPeriodRecord(resetsAt: reset, start: start)
    }
}

/// The decided period, in the defaults beside the snapshot.
struct AlibabaPeriodStore {
    static let key = "alibaba.period.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The usage with its monthly window's period start set, recording a newly decided period.
    func resolve(_ usage: AlibabaUsage, now: Date) -> AlibabaUsage {
        guard let index = usage.windows.firstIndex(where: \.isMonthly),
              let reset = usage.windows[index].resetsAt else { return usage }
        let known = load()
        let record = AlibabaPeriod.resolve(reset: reset, now: now, known: known)
        if record != known { save(record) }
        var windows = usage.windows
        windows[index].periodStart = record.start
        return AlibabaUsage(windows: windows)
    }

    func load() -> AlibabaPeriodRecord? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(AlibabaPeriodRecord.self, from: data)
    }

    private func save(_ record: AlibabaPeriodRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

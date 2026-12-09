import Foundation
import Testing
@testable import PlanMonitor

@Suite("Alibaba virtual week")
struct AlibabaVirtualWeekTests {
    /// A 31-day month: 2026-12-01 00:00 → 2027-01-01 00:00, UTC+8.
    private static let monthEnd = Date(timeIntervalSince1970: 1_798_732_800) // 2026-12-31T16:00:00Z
    private static let day: TimeInterval = 86_400

    private static func month(used: Double) -> AlibabaWindow {
        AlibabaWindow(
            key: "per1Month", count: 1, unit: .month, usedFraction: used,
            resetsAt: monthEnd, usedCredits: used * 80000, totalCredits: 80000
        )
    }

    private static var monthStart: Date { month(used: 0).resetsAt!.addingTimeInterval(-month(used: 0).duration!) }

    @Test func weeksAreCutBackFromTheResetWithAShortHead() throws {
        let month = Self.month(used: 0)
        #expect(month.duration == 31 * Self.day)
        let last = try #require(AlibabaVirtualWeek.span(month: month, at: Self.monthEnd.addingTimeInterval(-Self.day)))
        #expect(last.end == Self.monthEnd)
        #expect(last.days == 7)
        let mid = try #require(AlibabaVirtualWeek.span(month: month, at: Self.monthStart.addingTimeInterval(9 * Self.day)))
        #expect(mid.start == Self.monthStart.addingTimeInterval(3 * Self.day))
        #expect(mid.days == 7)
        let head = try #require(AlibabaVirtualWeek.span(month: month, at: Self.monthStart.addingTimeInterval(Self.day)))
        #expect(head.start == Self.monthStart)
        #expect(head.days == 3)
        // Exactly on a boundary: the week that starts there.
        let edge = try #require(AlibabaVirtualWeek.span(month: month, at: Self.monthEnd.addingTimeInterval(-7 * Self.day)))
        #expect(edge.start == Self.monthEnd.addingTimeInterval(-7 * Self.day))
    }

    /// A first period longer than a month (the user's plan, 2026-12-10): still a week.
    @Test func daysBeforeTheCalendarMonthStillGetAWeek() throws {
        let month = Self.month(used: 0.01)
        let now = Self.monthStart.addingTimeInterval(-Self.day)
        let span = try #require(AlibabaVirtualWeek.span(month: month, at: now))
        #expect(span.days == 7)
        #expect(span.start <= now && now < span.end)
        let baseline = try #require(AlibabaVirtualWeek.advance(nil, month: month, at: now))
        #expect(AlibabaVirtualWeek.window(month: month, baseline: baseline, at: now) != nil)
    }

    @Test func weekUseIsTheMonthlyGainOverTheWeeksShare() throws {
        let start = Self.monthStart.addingTimeInterval(10 * Self.day)
        // Last reading of week 1 at 10%, then 13% in week 2.
        let before = try #require(AlibabaVirtualWeek.advance(nil, month: Self.month(used: 0.10), at: start.addingTimeInterval(-3600)))
        let month = Self.month(used: 0.13)
        let now = start.addingTimeInterval(2 * Self.day)
        let baseline = try #require(AlibabaVirtualWeek.advance(before, month: month, at: now))
        #expect(abs(baseline.baseline - 0.10) < 1e-9)
        let week = try #require(AlibabaVirtualWeek.window(month: month, baseline: baseline, at: now))
        #expect(week.isVirtual)
        #expect(!week.isWeekly)
        #expect(week.serviceID == "virtual_week")
        #expect(week.segments == 7)
        #expect(week.duration == 7 * Self.day)
        #expect(week.resetsAt == start.addingTimeInterval(7 * Self.day))
        // 3% of the month over the week's share of what was left: 90% over 21 days, 7 of them = 30%.
        #expect(abs(week.usedFraction - 0.1) < 1e-9)
    }

    /// A month used exactly on its line puts the week exactly on its line too: both markers agree.
    @Test func onPaceMonthMeansOnPaceWeek() throws {
        let monthLength = 31 * Self.day
        let weekStart = Self.monthStart.addingTimeInterval(10 * Self.day)
        let atStart = Self.month(used: 10 * Self.day / monthLength)
        let baseline = try #require(AlibabaVirtualWeek.advance(nil, month: atStart, at: weekStart.addingTimeInterval(1)))
        let now = weekStart.addingTimeInterval(3 * Self.day)
        let month = Self.month(used: 13 * Self.day / monthLength)
        let week = try #require(AlibabaVirtualWeek.window(month: month, baseline: baseline, at: now))
        let elapsed = try #require(ServicePace.elapsed(resetsAt: week.resetsAt, duration: week.duration, now: now))
        #expect(abs(week.usedFraction - elapsed) < 1e-3)
    }

    /// No honest monthly marker before the calendar month starts (a first period longer than a month).
    @Test func noMonthMarkerBeforeTheMonthStarts() {
        let month = Self.month(used: 0.01)
        #expect(month.markerDuration(at: Self.monthStart.addingTimeInterval(-Self.day)) == nil)
        #expect(month.markerDuration(at: Self.monthStart.addingTimeInterval(Self.day)) == 31 * Self.day)
    }

    @Test func firstWeekStartsFromZeroAndAFreshInstallFromItsFirstReading() throws {
        let first = try #require(AlibabaVirtualWeek.advance(nil, month: Self.month(used: 0.05), at: Self.monthStart.addingTimeInterval(Self.day)))
        #expect(first.baseline == 0)
        let fresh = try #require(AlibabaVirtualWeek.advance(nil, month: Self.month(used: 0.20), at: Self.monthStart.addingTimeInterval(10 * Self.day)))
        #expect(fresh.baseline == 0.20)
    }

    @Test func baselineStaysWithinTheWeek() throws {
        let t0 = Self.monthStart.addingTimeInterval(8 * Self.day)
        let a = try #require(AlibabaVirtualWeek.advance(nil, month: Self.month(used: 0.20), at: t0))
        let b = try #require(AlibabaVirtualWeek.advance(a, month: Self.month(used: 0.25), at: t0.addingTimeInterval(Self.day)))
        #expect(b.baseline == 0.20)
        #expect(b.lastUsed == 0.25)
    }

    @Test func noVirtualWeekBesideARealOne() {
        let weekly = AlibabaWindow(key: "per1Week", count: 1, unit: .week, usedFraction: 0.1, resetsAt: Self.monthEnd)
        #expect(AlibabaVirtualWeek.source(in: AlibabaUsage(windows: [Self.month(used: 0.1), weekly])) == nil)
        #expect(AlibabaVirtualWeek.source(in: AlibabaUsage(windows: [Self.month(used: 0.1)])) != nil)
    }

    @Test func staleBaselineDrawsNothing() throws {
        let month = Self.month(used: 0.3)
        let old = try #require(AlibabaVirtualWeek.advance(nil, month: month, at: Self.monthStart.addingTimeInterval(2 * Self.day)))
        #expect(AlibabaVirtualWeek.window(month: month, baseline: old, at: Self.monthStart.addingTimeInterval(9 * Self.day)) == nil)
    }
}

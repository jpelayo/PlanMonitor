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

    @Test func monthIsCutIntoSevenDayWeeksWithAShortTail() throws {
        let month = Self.month(used: 0)
        #expect(month.duration == 31 * Self.day)
        let second = try #require(AlibabaVirtualWeek.span(month: month, at: Self.monthStart.addingTimeInterval(9 * Self.day)))
        #expect(second.start == Self.monthStart.addingTimeInterval(7 * Self.day))
        #expect(second.days == 7)
        let tail = try #require(AlibabaVirtualWeek.span(month: month, at: Self.monthStart.addingTimeInterval(29 * Self.day)))
        #expect(tail.days == 3)
        #expect(tail.end == Self.monthEnd)
    }

    @Test func weekUseIsTheMonthlyGainOverTheWeeksShare() throws {
        let start = Self.monthStart.addingTimeInterval(7 * Self.day)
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
        // 3% of the month over a 7/31 share.
        #expect(abs(week.usedFraction - 0.03 / (7.0 / 31.0)) < 1e-9)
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

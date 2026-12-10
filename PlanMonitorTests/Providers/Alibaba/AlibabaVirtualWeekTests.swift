import Foundation
import Testing
@testable import PlanMonitor

/// The virtual week is the monthly gauge zoomed (user spec, 2026-12-10): both lines in view, one day
/// on each side, 7…14 days, the month's own %.
@Suite("Alibaba virtual week")
struct AlibabaVirtualWeekTests {
    private static let day: TimeInterval = 86_400

    /// A 31-day month: 2026-12-11 00:00 → 2027-01-11 00:00 UTC+8 — the user's live reset.
    private static let reset = Date(timeIntervalSince1970: 1_799_596_800)
    private static let monthStart = reset.addingTimeInterval(-31 * day)

    private static func usage(used: Double, weekly: Bool = false) -> AlibabaUsage {
        var windows = [AlibabaWindow(
            key: "per1Month", count: 1, unit: .month, usedFraction: used,
            resetsAt: reset, usedCredits: used * 80000, totalCredits: 80000
        )]
        if weekly {
            windows.append(AlibabaWindow(key: "per1Week", count: 1, unit: .week, usedFraction: 0.1, resetsAt: reset))
        }
        return AlibabaUsage(windows: windows)
    }

    @Test func theMonthIsCalendarMonthBackFromTheReset() {
        #expect(Self.usage(used: 0).windows[0].duration == 31 * Self.day)
    }

    /// The user's reply on 2026-12-10, before the month starts: white line at day 0, use at 0.85 days.
    @Test func theLiveReplyBeforeTheMonthStarts() throws {
        let zoom = try #require(AlibabaVirtualWeek.make(usage: Self.usage(used: 0.0273718124015625), now: Self.monthStart.addingTimeInterval(-3600)))
        #expect(zoom.from == 0)
        #expect(zoom.to == 7)
        #expect(zoom.marker == 0)
        #expect(abs(zoom.fill - 0.0273718124015625 * 31 / 7) < 1e-9)
        #expect(Int(zoom.monthPercent) == 2)
    }

    /// The plan's worked example: 30-day month, day 10, 40% used → days 8–15, fill 4/7, line 2/7.
    @Test func theWorkedExample() {
        let (from, to) = AlibabaVirtualWeek.window(whiteLine: 10, useLine: 12, monthDays: 30)
        #expect(from == 8)
        #expect(to == 15)
    }

    @Test func bothLinesShareTheMonthsInstant() throws {
        let now = Self.monthStart.addingTimeInterval(10 * Self.day)
        let used = 11.5 / 31.0
        let zoom = try #require(AlibabaVirtualWeek.make(usage: Self.usage(used: used), now: now))
        #expect(zoom.from == 8 && zoom.to == 15)
        #expect(abs(zoom.marker - 2.0 / 7.0) < 1e-9)
        #expect(abs(zoom.fill - 3.5 / 7.0) < 1e-9)
        // Past the line in the zoom exactly when the month is past its line.
        #expect((zoom.fill > zoom.marker) == (used > 10.0 / 31.0))
    }

    @Test func atLeastSevenDaysOddDayOnTheRight() {
        // Both lines on day 10: 9…11 widened by 5 → 7…14.
        let (from, to) = AlibabaVirtualWeek.window(whiteLine: 10, useLine: 10, monthDays: 31)
        #expect(from == 7)
        #expect(to == 14)
    }

    @Test func atMostFourteenDaysAroundTheWhiteLine() {
        // Use far ahead: from the white line toward it, 14 days; the bar reads full.
        let ahead = AlibabaVirtualWeek.window(whiteLine: 5, useLine: 25, monthDays: 31)
        #expect(ahead.0 == 4 && ahead.1 == 18)
        // Use far behind: 14 days ending one past the white line; the bar reads empty.
        let behind = AlibabaVirtualWeek.window(whiteLine: 25, useLine: 2, monthDays: 31)
        #expect(behind.0 == 12 && behind.1 == 26)
        // Exactly 14 wide: kept as is.
        let fourteen = AlibabaVirtualWeek.window(whiteLine: 3, useLine: 15, monthDays: 31)
        #expect(fourteen.0 == 2 && fourteen.1 == 16)
    }

    @Test func staysInsideTheMonth() {
        let start = AlibabaVirtualWeek.window(whiteLine: 0.2, useLine: 0.1, monthDays: 31)
        #expect(start.0 == 0 && start.1 == 7)
        let end = AlibabaVirtualWeek.window(whiteLine: 30.5, useLine: 30.9, monthDays: 31)
        #expect(end.0 == 24 && end.1 == 31)
    }

    @Test func fillAndMarkerAreClamped() throws {
        let now = Self.monthStart.addingTimeInterval(25 * Self.day)
        let zoom = try #require(AlibabaVirtualWeek.make(usage: Self.usage(used: 0.02), now: now))
        #expect(zoom.days == 14)
        #expect(zoom.fill == 0)
        #expect(zoom.marker > 0 && zoom.marker <= 1)
    }

    @Test func noZoomBesideARealWeekOrWithoutAReset() {
        #expect(AlibabaVirtualWeek.make(usage: Self.usage(used: 0.1, weekly: true), now: Self.monthStart) == nil)
        let noReset = AlibabaUsage(windows: [AlibabaWindow(key: "per1Month", count: 1, unit: .month, usedFraction: 0.1, resetsAt: nil)])
        #expect(AlibabaVirtualWeek.make(usage: noReset, now: Self.monthStart) == nil)
    }

    /// The monthly window is exported with its marker, and nothing virtual is.
    @Test func theServiceExportsOnlyThePlansWindows() {
        #expect(Self.usage(used: 0.1).windows.map(\.serviceID) == ["month"])
    }
}

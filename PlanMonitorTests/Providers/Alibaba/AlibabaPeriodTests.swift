import Foundation
import Testing
@testable import PlanMonitor

/// Where the plan's period starts (Alibaba reports only the reset). The user's live plan,
/// 2026-12-10: reset 11 Jan 2027 00:00 UTC+8, bought on 10 Dec UTC+8, first read before 11 Dec.
@Suite("Alibaba period")
struct AlibabaPeriodTests {
    private static let day: TimeInterval = 86_400
    /// 2027-01-11 00:00 UTC+8.
    private static let reset = Date(timeIntervalSince1970: 1_799_596_800)
    /// 2026-12-11 00:00 UTC+8: one calendar month back.
    private static let calendarStart = reset.addingTimeInterval(-31 * day)
    /// 2026-12-10 00:00 UTC+8: the purchase day.
    private static let purchaseDay = reset.addingTimeInterval(-32 * day)

    private static func usage() -> AlibabaUsage {
        AlibabaUsage(windows: [AlibabaWindow(key: "per1Month", count: 1, unit: .month, usedFraction: 0.04, resetsAt: reset)])
    }

    @Test func theTwoStarts() {
        #expect(AlibabaPeriod.calendarStart(before: Self.reset) == Self.calendarStart)
        #expect(AlibabaPeriod.purchaseDayStart(before: Self.reset) == Self.purchaseDay)
    }

    /// Alibaba's own example: bought 20 Nov, ends 21 Dec 00:00 UTC+8 → the purchase day is 20 Nov.
    @Test func alibabasDocumentedExample() {
        let end = Date(timeIntervalSince1970: 1_608_480_000) // 2020-12-21 00:00 UTC+8
        let november20 = Date(timeIntervalSince1970: 1_605_801_600) // 2020-11-20 00:00 UTC+8
        #expect(AlibabaPeriod.purchaseDayStart(before: end) == november20)
    }

    @Test func aReadingBeforeTheCalendarMonthProvesAFirstPeriod() {
        // 2026-12-10 07:35 UTC, the user's screenshot.
        let now = Date(timeIntervalSince1970: 1_796_888_100)
        let record = AlibabaPeriod.resolve(reset: Self.reset, now: now, known: nil)
        #expect(record.start == Self.purchaseDay)
    }

    @Test func withNoProofTheCalendarMonthStands() {
        let record = AlibabaPeriod.resolve(reset: Self.reset, now: Self.calendarStart.addingTimeInterval(Self.day), known: nil)
        #expect(record.start == Self.calendarStart)
    }

    @Test func theDecisionIsKeptForItsResetAndRedoneForTheNext() {
        let proven = AlibabaPeriodRecord(resetsAt: Self.reset, start: Self.purchaseDay)
        let later = Self.calendarStart.addingTimeInterval(5 * Self.day)
        #expect(AlibabaPeriod.resolve(reset: Self.reset, now: later, known: proven) == proven)
        // The renewal: 11 Feb 00:00 UTC+8, exactly a calendar month.
        let nextReset = Self.reset.addingTimeInterval(31 * Self.day)
        let next = AlibabaPeriod.resolve(reset: nextReset, now: Self.reset.addingTimeInterval(60), known: proven)
        #expect(next.start == Self.reset)
    }

    @Test func theStoreSetsTheMonthsStartAndRemembersIt() {
        withDefaults { defaults in
            let store = AlibabaPeriodStore(defaults: defaults)
            let early = Date(timeIntervalSince1970: 1_796_888_100)
            let first = store.resolve(Self.usage(), now: early)
            #expect(first.windows[0].periodStart == Self.purchaseDay)
            #expect(first.windows[0].duration == 32 * Self.day)
            #expect(first.windows[0].segments == 32)
            // A later launch, after the calendar month began: still the first period.
            let again = AlibabaPeriodStore(defaults: defaults).resolve(Self.usage(), now: Self.calendarStart.addingTimeInterval(3 * Self.day))
            #expect(again.windows[0].duration == 32 * Self.day)
        }
    }

    /// The user's screenshot moment: the white line is 0.65 days in, not at the left edge.
    @Test func theWhiteLineIsOffTheLeftEdge() throws {
        let now = Date(timeIntervalSince1970: 1_796_888_100)
        let record = AlibabaPeriod.resolve(reset: Self.reset, now: now, known: nil)
        var usage = Self.usage()
        usage.windows[0].periodStart = record.start
        let zoom = try #require(AlibabaVirtualWeek.make(usage: usage, now: now))
        #expect(zoom.from == 0 && zoom.to == 7)
        let elapsedDays = now.timeIntervalSince(Self.purchaseDay) / Self.day
        #expect(abs(elapsedDays - 0.649) < 0.001)
        #expect(abs(zoom.marker - elapsedDays / 7) < 1e-9)
        #expect(abs(zoom.fill - 0.04 * 32 / 7) < 1e-9)
    }
}

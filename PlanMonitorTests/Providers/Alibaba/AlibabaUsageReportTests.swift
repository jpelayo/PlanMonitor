import Foundation
import Testing
@testable import PlanMonitor

@Suite("Alibaba usage reply")
struct AlibabaUsageReportTests {

    @Test func theLiveReplyGivesOneMonthlyWindowWithCredits() throws {
        let usage = try AlibabaUsageReport.parse(AlibabaFixtures.reply)
        #expect(usage.windows.count == 1)
        let month = try #require(usage.windows.first)
        #expect(month.key == "per1Month")
        #expect(month.isMonthly)
        #expect(Int(month.usedPercent * 100) == 155)          // 1.55…%
        #expect(month.usedCredits == 1247.5706037)
        #expect(month.totalCredits == 80000)
        #expect(month.resetsAt == Date(timeIntervalSince1970: 1_799_596_800))
        #expect(month.creditsText == "1247.57 / 80000")
        #expect(month.serviceID == "month")
    }

    @Test func stringNumbersAndExtraWindowsAreReadAndSorted() throws {
        let usage = try AlibabaUsageReport.parse(AlibabaFixtures.team)
        #expect(usage.windows.map(\.serviceID) == ["5h", "7d", "month"])
        #expect(usage.windows[2].usedFraction == 0.5)
        #expect(usage.windows[1].isExhausted)
        #expect(usage.windows[0].creditsText == nil)
        #expect(usage.menuBarWindow?.serviceID == "7d")
        #expect(usage.worstUsedFraction == 1)
    }

    @Test func blsMissingSignInIsNotSignedIn() {
        #expect(throws: AlibabaRunError.notSignedIn) { try AlibabaUsageReport.parse(AlibabaFixtures.notSignedIn) }
    }

    @Test func theGatewaysNotLoginedIsNotSignedIn() {
        #expect(throws: AlibabaRunError.notSignedIn) { try AlibabaUsageReport.parse(AlibabaFixtures.notLogined) }
    }

    @Test func noFiguresMeansNoPlan() {
        #expect(throws: AlibabaRunError.noPlan) { try AlibabaUsageReport.parse(AlibabaFixtures.noPlan) }
    }

    @Test func anythingElseIsAChangedReply() {
        #expect(throws: AlibabaRunError.reportChanged) { try AlibabaUsageReport.parse(Data("{}".utf8)) }
        #expect(throws: AlibabaRunError.reportChanged) { try AlibabaUsageReport.parse(Data("not json".utf8)) }
        #expect(throws: AlibabaRunError.reportChanged) {
            try AlibabaUsageReport.parse(Data(#"{"error":{"code":1,"message":"x"}}"#.utf8))
        }
    }

    /// One calendar month back from the reset, in UTC+8, whatever the month's length.
    @Test func monthsAreCalendarMonthsInUTCPlus8() {
        func days(resetting isoUTC: String) -> Int? {
            let formatter = ISO8601DateFormatter()
            let window = AlibabaWindow(
                key: "per1Month", count: 1, unit: .month, usedFraction: 0,
                resetsAt: formatter.date(from: isoUTC), usedCredits: nil, totalCredits: nil
            )
            return window.segments
        }
        // Midnight UTC+8 is 16:00 UTC the day before.
        #expect(days(resetting: "2027-01-11T16:00:00Z") == 31)   // 12 Dec → 12 Jan
        #expect(days(resetting: "2027-03-11T16:00:00Z") == 28)   // 12 Feb → 12 Mar
        #expect(days(resetting: "2027-04-30T16:00:00Z") == 30)   // 1 Apr → 1 May
    }

    @Test func fixedWindowsHaveFixedLengths() {
        let fiveHour = AlibabaWindow(key: "per5Hour", count: 5, unit: .hour, usedFraction: 0, resetsAt: nil, usedCredits: nil, totalCredits: nil)
        let week = AlibabaWindow(key: "per1Week", count: 1, unit: .week, usedFraction: 0, resetsAt: nil, usedCredits: nil, totalCredits: nil)
        let fiveHours: TimeInterval = 5 * 3600
        let sevenDays: TimeInterval = 7 * 86_400
        #expect(fiveHour.duration == fiveHours)
        #expect(fiveHour.segments == nil)
        #expect(week.duration == sevenDays)
        #expect(week.segments == 7)
    }

    /// Dot decimal, no thousands separator, at most two decimals, trailing zeros dropped.
    @Test func creditsAreWrittenPlainly() {
        #expect(AlibabaWindow.plain(1247.5706037) == "1247.57")
        #expect(AlibabaWindow.plain(80000) == "80000")
        #expect(AlibabaWindow.plain(12.5) == "12.5")
        #expect(AlibabaWindow.plain(0.001) == "0")
        #expect(AlibabaWindow.plain(1234567.891) == "1234567.89")
    }
}

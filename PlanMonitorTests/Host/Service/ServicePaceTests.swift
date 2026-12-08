import Foundation
import Testing
@testable import PlanMonitor

struct ServicePaceTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let week: TimeInterval = 7 * 24 * 3600

    /// A weekly window `elapsedDays` into its week.
    func weekly(used: Double, elapsedDays: Double, id: String = "7d") -> ServiceWindow {
        ServiceWindow(
            id: id, used: used,
            resetsAt: now.addingTimeInterval(week - elapsedDays * 86_400),
            duration: week, marker: true
        )
    }

    // MARK: pace

    /// User rule 2026-12-08: past the white line is over-used, however early. The case that hid it:
    /// MiniMax's weekly window 6 hours after reset, 8% used.
    @Test func paceIsGivenFromTheFirstMinute() {
        let sixHours = 6.0 / 168
        let pace = ServicePace.pace(used: 8, expectedFraction: sixHours)
        #expect(pace != nil && pace! > 2)
        #expect(ServicePace.isOver(used: 8, expectedFraction: sixHours))
        #expect(ServicePace.pace(used: 3, expectedFraction: 0.049) != nil)
        #expect(ServicePace.pace(used: 1, expectedFraction: 0) == ServicePace.paceCap)
        #expect(ServicePace.pace(used: 0, expectedFraction: 0) == nil)
        #expect(!ServicePace.isOver(used: 0, expectedFraction: 0))
        #expect(!ServicePace.isOver(used: 50, expectedFraction: 0.5))
        #expect(!ServicePace.isOver(used: 40, expectedFraction: nil))
    }

    @Test func anOverUsedWindowIsListedAndRanksBelowOnPaceOnes() {
        let early = ServiceWindow(id: "7d", used: 8, resetsAt: now.addingTimeInterval(162 * 3600), duration: week, marker: true)
        let availability = ServicePace.availability([early], now: now)!
        #expect(availability.over == ["7d"])
        #expect(availability.slack < 0)
        let minimax = report("minimax", windows: [early])
        let claude = report("claude", windows: [weekly(used: 30, elapsedDays: 3.5)])
        #expect(ServicePace.rank([minimax, claude], now: now).map(\.id) == ["claude", "minimax"])
    }

    @Test func paceIsZeroWithNothingUsedAndOneOnTheLine() {
        #expect(ServicePace.pace(used: 0, expectedFraction: 0.5) == 0)
        #expect(ServicePace.pace(used: 50, expectedFraction: 0.5) == 1)
    }

    @Test func anExhaustedWindowSaysHowEarlyItRanOut() {
        #expect(ServicePace.pace(used: 100, expectedFraction: 0.25) == 4)
        #expect(ServicePace.pace(used: 120, expectedFraction: 0.25) == 4)
    }

    @Test func paceNeverExceedsTheCap() {
        #expect(ServicePace.pace(used: 100, expectedFraction: 0.05) == 20)
        #expect(ServicePace.pace(used: 100, expectedFraction: 0.0001) == ServicePace.paceCap)
    }

    @Test func noMarkerMeansNoExpectedAndNoPace() {
        let window = ServiceWindow(id: "5h", used: 40, resetsAt: now.addingTimeInterval(3600), duration: 5 * 3600, marker: false)
        #expect(ServicePace.expectedFraction(window, now: now) == nil)
    }

    @Test func expectedMatchesTheDropdownMarker() {
        let window = weekly(used: 40, elapsedDays: 4)
        let marker = UsageWindowKind.elapsedFraction(resetsAt: window.resetsAt, duration: UsageWindowKind.sevenDays, now: now)
        #expect(ServicePace.expectedFraction(window, now: now) == marker)
    }

    // MARK: left, ttr, rate, out

    @Test func rateIsWhatCanStillBeSpentPerHour() {
        // 60% left, 30 hours to go: 2% an hour.
        #expect(ServicePace.rate(left: 60, ttr: 30 * 3600) == 2)
        #expect(ServicePace.rate(left: 60, ttr: 0) == nil)
        #expect(ServicePace.rate(left: 60, ttr: nil) == nil)
    }

    @Test func outIsOnlyGivenWhenAheadOfTheLine() {
        // Half the week gone, 75% used: 75%/3.5 days, so 25% takes another 1.1667 days.
        let out = ServicePace.runsOutIn(used: 75, pace: 1.5, expectedFraction: 0.5, duration: week)
        #expect(out == Int((25 / (75 / (0.5 * week))).rounded()))
        #expect(ServicePace.runsOutIn(used: 40, pace: 0.8, expectedFraction: 0.5, duration: week) == nil)
        #expect(ServicePace.runsOutIn(used: 100, pace: 2, expectedFraction: 0.5, duration: week) == 0)
    }

    @Test func timeToResetIsWholeSecondsNeverNegative() {
        #expect(ServicePace.timeToReset(now.addingTimeInterval(90.4), now: now) == 90)
        #expect(ServicePace.timeToReset(now.addingTimeInterval(-5), now: now) == 0)
        #expect(ServicePace.timeToReset(nil, now: now) == nil)
    }

    // MARK: availability

    @Test func nowIsTheSmallestLeftAndBindIsThatWindow() {
        let five = ServiceWindow(id: "5h", used: 90, resetsAt: now.addingTimeInterval(1800), duration: 5 * 3600, marker: false)
        let availability = ServicePace.availability([five, weekly(used: 30, elapsedDays: 3.5)], now: now)!
        #expect(availability.now == 10)
        #expect(availability.bind == "5h")
        #expect(availability.free == 1800)
    }

    @Test func availabilityPaceIsTheHighestWindowPace() {
        let availability = ServicePace.availability(
            [weekly(used: 40, elapsedDays: 3.5, id: "a"), weekly(used: 70, elapsedDays: 3.5, id: "b")], now: now
        )!
        #expect(availability.pace == 1.4)
    }

    @Test func availabilityPaceIsAbsentWhenNoWindowHasOne() {
        let five = ServiceWindow(id: "5h", used: 20, resetsAt: now.addingTimeInterval(1800), duration: 5 * 3600, marker: false)
        #expect(ServicePace.availability([five], now: now)?.pace == nil)
    }

    @Test func slackCountsAWindowWithoutPaceAsItsLeft() {
        // Weekly on pace 0.8 → 20 unused; the 5-hour window has no pace → its left, 15.
        let five = ServiceWindow(id: "5h", used: 85, resetsAt: now.addingTimeInterval(1800), duration: 5 * 3600, marker: false)
        let availability = ServicePace.availability([five, weekly(used: 40, elapsedDays: 3.5)], now: now)!
        #expect(availability.slack == 15)
    }

    // MARK: rank

    func report(_ id: String, windows: [ServiceWindow], paid: Bool = false, money: [ServiceMoney] = []) -> ServiceProviderReport {
        ServiceProviderReport(id: id, state: .connected, windows: windows, money: money, billing: paid ? .payg : .sub)
    }

    @Test func aProviderWithNothingLeftSortsLast() {
        let empty = report("empty", windows: [weekly(used: 100, elapsedDays: 6)])
        let some = report("some", windows: [weekly(used: 95, elapsedDays: 1)])
        #expect(ServicePace.rank([empty, some], now: now).map(\.id) == ["some", "empty"])
    }

    @Test func higherSlackComesFirstThenHigherNow() {
        let lazy = report("lazy", windows: [weekly(used: 20, elapsedDays: 3.5)])   // pace 0.4, slack 60
        let busy = report("busy", windows: [weekly(used: 45, elapsedDays: 3.5)])   // pace 0.9, slack 10
        #expect(ServicePace.rank([busy, lazy], now: now).map(\.id) == ["lazy", "busy"])

        let five = { (id: String, used: Double) in
            report(id, windows: [ServiceWindow(id: "5h", used: used, resetsAt: nil, duration: nil, marker: false)])
        }
        // Equal slack is impossible here without pace; ties on slack fall to `now`.
        let a = five("a", 30), b = five("b", 30)
        #expect(ServicePace.rank([b, a], now: now).map(\.id) == ["a", "b"])
    }

    @Test func paidProvidersGoInPaidNotRank() {
        let paid = report("router", windows: [], paid: true, money: [ServiceMoney(id: "credit", left: 12, currency: "USD")])
        let richer = report("console", windows: [], paid: true, money: [ServiceMoney(id: "credit", left: 40, currency: "USD")])
        let quota = report("claude", windows: [weekly(used: 10, elapsedDays: 3)])
        #expect(ServicePace.rank([paid, quota, richer], now: now).map(\.id) == ["claude"])
        #expect(ServicePace.paid([paid, quota, richer]).map(\.id) == ["console", "router"])
    }

    @Test func disconnectedProvidersAreNeverRanked() {
        var signedOut = report("x", windows: [weekly(used: 10, elapsedDays: 3)])
        signedOut.state = .signedOut
        #expect(ServicePace.rank([signedOut], now: now).isEmpty)
    }
}

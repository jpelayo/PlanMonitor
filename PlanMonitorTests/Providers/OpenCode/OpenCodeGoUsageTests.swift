import AppKit
import Foundation
import Testing
@testable import PlanMonitor

/// The Go subscription's three windows and the credit balance: decoding, the menu bar, the ring, the
/// tint, and how a poll of two endpoints becomes one snapshot.
@Suite("OpenCode Go")
struct OpenCodeGoUsageTests {
    private static let fetchedAt = Date(timeIntervalSince1970: 1_792_000_000)

    // MARK: - Decoding

    @Test func theCapturedPayloadDecodes() throws {
        let go = try #require(try OpenCodeFixtures.go(OpenCodeFixtures.goUsage))

        #expect(go.rolling == OpenCodeGoWindow(usedPercent: 0, resetsAt: OpenCodeFixtures.utc("2026-10-22T22:29:03Z"), isRateLimited: false))
        #expect(go.weekly?.resetsAt == OpenCodeFixtures.utc("2026-10-26T00:00:00Z"))
        #expect(go.monthly?.resetsAt == OpenCodeFixtures.utc("2026-11-22T16:42:21Z"))
        #expect(!go.isRateLimited)
    }

    @Test func aRateLimitedWindowIsFull() throws {
        let go = try #require(try OpenCodeFixtures.go(OpenCodeFixtures.goUsageLimited))
        #expect(go.rolling?.isRateLimited == true)
        #expect(go.weekly?.isRateLimited == false)
        #expect(go.isRateLimited)
        #expect(go.worstUsedFraction == 1)
    }

    @Test func aFullWindowIsLimitedWhateverItsStatus() {
        #expect(OpenCodeGoWindow(status: "ok", percent: 100, resetsAt: nil).isRateLimited)
        #expect(OpenCodeGoWindow(status: "rate-limited", percent: 40, resetsAt: nil).effectivePercent == 100)
        #expect(OpenCodeGoWindow(status: nil, percent: 140, resetsAt: nil).usedPercent == 100)
        #expect(OpenCodeGoWindow(status: nil, percent: -5, resetsAt: nil).usedPercent == 0)
    }

    /// A window without a percentage is not reported, never 0%; no window at all is no Go.
    @Test func missingFieldsAreNotReported() throws {
        let partial = try #require(try OpenCodeFixtures.go(#"{"usage":{"rolling":{"status":"ok"},"weekly":{"percent":"12"}}}"#))
        #expect(partial.rolling == nil)
        #expect(partial.weekly?.usedPercent == 12)
        #expect(partial.monthly == nil)

        #expect(try OpenCodeFixtures.go(#"{"usage":{}}"#) == nil)
        #expect(try OpenCodeFixtures.go(#"{}"#) == nil)
    }

    // MARK: - Menu bar

    private func resolve(
        _ display: OpenCodeMenuBarDisplay,
        _ go: OpenCodeGoUsage?,
        balance: OpenCodeBalance? = nil,
        remaining: Bool = false,
        style: CurrencyStyle = .default
    ) -> OpenCodeMenuBarDigits.Resolved {
        OpenCodeMenuBarDigits.resolve(display: display, go: go, balance: balance, showRemainingPercent: remaining, style: style)
    }

    private func text(_ display: OpenCodeMenuBarDisplay, _ go: OpenCodeGoUsage?, balance: OpenCodeBalance? = nil, remaining: Bool = false) -> String? {
        resolve(display, go, balance: balance, remaining: remaining).text
    }

    @Test func eachChoiceReadsItsWindowInEitherSense() throws {
        let go = try OpenCodeFixtures.go(OpenCodeFixtures.goUsageLimited)
        #expect(text(.goRolling, go) == "100%")
        #expect(text(.goWeekly, go) == "61%")
        #expect(text(.goMonthly, go) == "24%")
        #expect(text(.goRolling, go, remaining: true) == "0%")
        #expect(text(.goWeekly, go, remaining: true) == "39%")
        #expect(text(.goMonthly, go, remaining: true) == "76%")
        #expect(OpenCodeMenuBarDisplay.default == .goRolling)
    }

    @Test func aMissingWindowFallsBackToTheNearestOne() {
        let weeklyOnly = OpenCodeGoUsage(weekly: OpenCodeGoWindow(usedPercent: 61, resetsAt: nil, isRateLimited: false))
        #expect(text(.goRolling, weeklyOnly) == "61%")
        #expect(text(.goMonthly, weeklyOnly) == "61%")

        let monthlyOnly = OpenCodeGoUsage(monthly: OpenCodeGoWindow(usedPercent: 24, resetsAt: nil, isRateLimited: false))
        #expect(text(.goRolling, monthlyOnly) == "24%")
    }

    @Test func noFiguresDrawNothing() {
        for display in OpenCodeMenuBarDisplay.allCases {
            let resolved = resolve(display, nil)
            #expect(resolved.text == nil, "\(display.rawValue)")
            #expect(resolved.severityFraction == nil)
        }
    }

    @Test func severityIsTheUsedShareWhateverTheSense() throws {
        let go = try OpenCodeFixtures.go(OpenCodeFixtures.goUsageLimited)
        let resolved = resolve(.goWeekly, go, remaining: true)
        #expect(resolved.severityFraction == 0.61)
    }

    // MARK: - Menu bar: the balance

    @Test func theBalanceChoiceShowsWholeUnitsInTheUsersStyle() throws {
        let balance = OpenCodeFixtures.prepaid("29.61")
        #expect(text(.balance, nil, balance: balance) == "29$")
        #expect(resolve(.balance, nil, balance: balance, style: .codeBefore).text == "USD 29")
        #expect(text(.balance, nil, balance: OpenCodeFixtures.prepaid("12345.67")) == "12.3k$")
        #expect(resolve(.balance, nil, balance: balance).severityFraction == nil)
        // No balance is nothing, never 0$, whatever Go says.
        #expect(text(.balance, try OpenCodeFixtures.go(OpenCodeFixtures.goUsage)) == nil)
    }

    @Test func aSpentBalanceIsRedAndNeverNegative() {
        let resolved = resolve(.balance, nil, balance: OpenCodeFixtures.prepaid("-0.40"))
        #expect(resolved.text == "0$")
        #expect(resolved.severityFraction == 1)
    }

    /// User decision 2026-10-22: a full Go window shows the balance, as long as there is some.
    @Test func aFullWindowSwitchesToTheBalance() throws {
        let limited = try OpenCodeFixtures.go(OpenCodeFixtures.goUsageLimited)   // 5-hour rate-limited
        let balance = OpenCodeFixtures.prepaid("29.61")
        #expect(text(.goRolling, limited, balance: balance) == "29$")
        #expect(text(.goWeekly, limited, balance: balance) == "61%")              // not full
        #expect(text(.goRolling, limited) == "100%")                               // no balance read
        #expect(text(.goRolling, limited, balance: OpenCodeFixtures.prepaid("0")) == "100%")

        // 100% counts as full whatever the status says.
        let full = OpenCodeGoUsage(rolling: OpenCodeGoWindow(status: "ok", percent: 100, resetsAt: nil))
        #expect(text(.goRolling, full, balance: balance) == "29$")
    }

    // MARK: - Ring and tint

    @Test func goRingsFillWithWhatIsLeft() throws {
        var snapshot = OpenCodeSnapshot.empty
        snapshot.go = try OpenCodeFixtures.go(OpenCodeFixtures.goUsageLimited)
        #expect(OpenCodeRingSource.goRolling.fill(for: snapshot) == 0)
        // 1 − 0.61 = 0.39, five dashes of twelve.
        #expect(OpenCodeRingSource.goWeekly.fill(for: snapshot) == 5.0 / 12.0)
        #expect(OpenCodeRingSource.goMonthly.fill(for: snapshot) == 9.0 / 12.0)
        #expect(OpenCodeRingSource.goWeekly.fill(for: .empty) == nil)
    }

    /// The icon is the tightest Go window: a rate-limited one is red.
    @Test func theIconTakesTheWorstGoWindow() throws {
        var snapshot = OpenCodeSnapshot(
            go: try OpenCodeFixtures.go(OpenCodeFixtures.goUsageLimited),
            balance: OpenCodeFixtures.prepaid("29.61"),
            fetchedAt: Self.fetchedAt
        )
        func tint() -> NSColor? {
            OpenCodeMenuBarLabel.make(
                snapshot: snapshot,
                connectionState: .connected(keyPrefix: "oc_sk_0123456789ab"),
                display: .goWeekly,
                showRemainingPercent: false,
                currencyStyle: .default,
                ringFill: nil,
                font: MenuBarLabel.defaultFont
            ).symbolTint
        }
        #expect(tint() == .systemRed)

        snapshot.go = OpenCodeGoUsage(rolling: OpenCodeGoWindow(usedPercent: 10, resetsAt: nil, isRateLimited: false))
        #expect(tint() == .systemGreen)
    }

    // MARK: - Window lengths

    @Test func theMonthlyWindowRunsOneCalendarMonthBackFromItsReset() throws {
        let reset = OpenCodeFixtures.utc("2026-11-22T16:42:21Z")
        let duration = try #require(OpenCodeGoUsage.monthlyDuration(endingAt: reset))
        #expect(duration == 31 * 24 * 3600)          // 22 Oct → 22 Nov
        #expect(OpenCodeGoUsage.monthlyDuration(endingAt: nil) == nil)
    }

    /// One bar segment per day of the window, whatever month it spans.
    @Test func theMonthlyBarHasOneSegmentPerDay() {
        #expect(OpenCodeGoUsage.monthlyDays(endingAt: OpenCodeFixtures.utc("2026-11-22T16:42:21Z")) == 31)
        #expect(OpenCodeGoUsage.monthlyDays(endingAt: OpenCodeFixtures.utc("2027-03-22T16:42:21Z")) == 28)
        #expect(OpenCodeGoUsage.monthlyDays(endingAt: OpenCodeFixtures.utc("2028-03-22T16:42:21Z")) == 29)
        #expect(OpenCodeGoUsage.monthlyDays(endingAt: OpenCodeFixtures.utc("2026-12-22T16:42:21Z")) == 30)
        #expect(OpenCodeGoUsage.monthlyDays(endingAt: nil) == nil)
    }

    // MARK: - One poll, two endpoints

    private static let balance = OpenCodeFixtures.prepaid("29.61")

    @Test func eitherHalfIsEnough() throws {
        // No Go and no balance: this key reads nothing at all.
        let nothing = OpenCodePollOutcome.make(balance: .success(nil), go: .success(nil), fetchedAt: Self.fetchedAt)
        #expect(nothing == .failure(.missingScope))

        let go = try #require(try OpenCodeFixtures.go(OpenCodeFixtures.goUsage))
        let goOnly = try OpenCodePollOutcome.make(balance: .success(nil), go: .success(go), fetchedAt: Self.fetchedAt).get()
        #expect(goOnly.balance == .unreadable)
        #expect(goOnly.go == .read(go))

        let balanceOnly = try OpenCodePollOutcome.make(balance: .success(Self.balance), go: .success(nil), fetchedAt: Self.fetchedAt).get()
        #expect(balanceOnly.balance == .read(Self.balance))
        #expect(balanceOnly.go == .unreadable)
    }

    @Test func aRefusedKeyIsDefinitiveFromEitherEndpoint() {
        #expect(OpenCodePollOutcome.make(balance: .success(Self.balance), go: .failure(.unauthorized), fetchedAt: Self.fetchedAt) == .failure(.unauthorized))
        #expect(OpenCodePollOutcome.make(balance: .failure(.unauthorized), go: .success(nil), fetchedAt: Self.fetchedAt) == .failure(.unauthorized))
    }

    @Test func nothingReadIsAFailedCycle() {
        let offline = OpenCodeAPIError.network("offline")
        #expect(OpenCodePollOutcome.make(balance: .failure(offline), go: .failure(offline), fetchedAt: Self.fetchedAt) == .failure(offline))
        #expect(OpenCodePollOutcome.make(balance: .success(nil), go: .failure(offline), fetchedAt: Self.fetchedAt) == .failure(offline))
    }

    /// One endpoint failing never blanks the other: the half keeps what was on screen.
    @Test func aTransientHalfKeepsThePreviousFigures() throws {
        let go = try #require(try OpenCodeFixtures.go(OpenCodeFixtures.goUsage))
        let previous = OpenCodeSnapshot(go: go, balance: Self.balance, fetchedAt: Self.fetchedAt)
        let later = Self.fetchedAt.addingTimeInterval(300)

        let balanceBlipped = OpenCodeSnapshot.merging(previous: previous, balance: .unchanged, go: .read(go), fetchedAt: later)
        #expect(balanceBlipped.balance == Self.balance)
        #expect(balanceBlipped.go == go)
        #expect(balanceBlipped.fetchedAt == later)

        let goBlipped = OpenCodeSnapshot.merging(previous: previous, balance: .read(Self.balance), go: .unchanged, fetchedAt: later)
        #expect(goBlipped.go == go)

        let goGone = OpenCodeSnapshot.merging(previous: previous, balance: .read(Self.balance), go: .unreadable, fetchedAt: later)
        #expect(goGone.go == nil)

        let balanceRefused = OpenCodeSnapshot.merging(previous: previous, balance: .unreadable, go: .read(go), fetchedAt: later)
        #expect(balanceRefused.balance == nil)
        #expect(balanceRefused.go == go)
    }

    // MARK: - Session time

    /// Only counters that grow: the balance is a remaining figure and never feeds the tracker.
    @MainActor
    @Test func onlyGoPercentagesFeedTheSessionTracker() throws {
        let snapshot = OpenCodeSnapshot(
            go: try OpenCodeFixtures.go(OpenCodeFixtures.goUsageLimited),
            balance: Self.balance,
            fetchedAt: Self.fetchedAt
        )
        let ids = OpenCodeViewModel.activitySignals(for: snapshot).map(\.id)
        #expect(ids == ["goRolling", "goWeekly", "goMonthly"])
    }

    // MARK: - Grouped Balances row

    @Test func theGroupedRowIsTheSpendableCreditWhenConnected() {
        let snapshot = OpenCodeSnapshot(go: nil, balance: Self.balance, fetchedAt: Self.fetchedAt)
        let lines = OpenCodeGroupedBalance.lines(snapshot: snapshot, connectionState: .connected(keyPrefix: "oc_sk_x"), style: .default)
        #expect(lines.count == 1)
        #expect(lines.first?.id == "opencode.credit")
        #expect(lines.first?.amount == "29.61$")
        #expect(lines.first?.critical == false)

        let spent = OpenCodeSnapshot(go: nil, balance: OpenCodeFixtures.prepaid("0"), fetchedAt: Self.fetchedAt)
        #expect(OpenCodeGroupedBalance.lines(snapshot: spent, connectionState: .connected(keyPrefix: "oc_sk_x"), style: .default).first?.critical == true)
    }

    /// No balance read, or a key that is not connected: no row (the section carries the buttons).
    @Test func noGroupedRowWithoutAReadBalance() {
        let withBalance = OpenCodeSnapshot(go: nil, balance: Self.balance, fetchedAt: Self.fetchedAt)
        #expect(OpenCodeGroupedBalance.lines(snapshot: .empty, connectionState: .connected(keyPrefix: "oc_sk_x"), style: .default).isEmpty)
        #expect(OpenCodeGroupedBalance.lines(snapshot: withBalance, connectionState: .disconnected, style: .default).isEmpty)
        #expect(OpenCodeGroupedBalance.lines(snapshot: withBalance, connectionState: .invalidKey(keyPrefix: "oc_sk_x", reason: "r"), style: .default).isEmpty)
    }
}

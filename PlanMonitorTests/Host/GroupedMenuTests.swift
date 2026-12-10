import AppKit
import Foundation
import Testing
@testable import PlanMonitor

/// The grouped menu-bar item: when it takes effect, what its label is, how its rows write a
/// fraction and a reset, and that the preference behind it persists.
@Suite("Grouped menu-bar item")
@MainActor
struct GroupedMenuTests {

    // MARK: - Rule

    @Test func oneProviderNeverGroups() {
        #expect(!GroupedMenuRule.isEffective(preference: true, enabledCount: 1))
        #expect(!GroupedMenuRule.offersSwitch(enabledCount: 1))
    }

    @Test(arguments: [2, 3, 6])
    func twoOrMoreGroupWhenAsked(_ count: Int) {
        #expect(GroupedMenuRule.isEffective(preference: true, enabledCount: count))
        #expect(GroupedMenuRule.offersSwitch(enabledCount: count))
    }

    @Test func offMeansOff() {
        #expect(!GroupedMenuRule.isEffective(preference: false, enabledCount: 6))
    }

    // MARK: - Preference

    @Test func groupingDefaultsToOffAndIsNotWrittenUntilChosen() {
        withDefaults { defaults in
            let preferences = GlobalPreferences(defaults: defaults, readLoginItem: false)
            #expect(!preferences.groupMenuBarItems)
            #expect(defaults.object(forKey: "groupMenuBarItems") == nil)
        }
    }

    @Test func aChosenGroupingSurvivesARelaunch() {
        withDefaults { defaults in
            GlobalPreferences(defaults: defaults, readLoginItem: false).groupMenuBarItems = true
            #expect(GlobalPreferences(defaults: defaults, readLoginItem: false).groupMenuBarItems)
        }
    }

    // MARK: - Label

    @Test func theLabelIsAPlainRingWithNoText() {
        let label = GroupedMenuBarLabel.make()
        #expect(label.symbolName == "ring.dashed")
        #expect(label.text == nil)
        #expect(label.symbolTint == nil)
        #expect(label.textTint == nil)
        #expect(label.variableValue == nil)
        #expect(label.accessibilityLabel == "PlanMonitor")
    }

    // MARK: - Row

    @Test func fractionsAreClampedAndWrittenWithoutTheLocale() {
        #expect(CompactGaugeRow.percentText(CompactGaugeRow.clamped(1.3)) == "100%")
        #expect(CompactGaugeRow.percentText(CompactGaugeRow.clamped(-0.2)) == "0%")
        #expect(CompactGaugeRow.percentText(CompactGaugeRow.clamped(.nan)) == "0%")
    }

    /// Truncated like every dropdown's "N% used", and a whole percent survives the trip through a
    /// fraction (29 / 100 * 100 is 28.999… in floating point).
    @Test func percentsTruncateLikeTheDropdowns() {
        #expect(CompactGaugeRow.percentText(CompactGaugeRow.clamped(0.426)) == "42%")
        #expect(CompactGaugeRow.percentText(CompactGaugeRow.clamped(29.0 / 100)) == "29%")
        #expect(CompactGaugeRow.percentText(CompactGaugeRow.clamped(57.0 / 100)) == "57%")
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func underAnHourIsMinutes() {
        #expect(CompactGaugeRow.resetText(now.addingTimeInterval(59 * 60 + 30), now: now) == "59m")
        #expect(CompactGaugeRow.resetText(now.addingTimeInterval(20), now: now) == "1m")
    }

    @Test func underADayIsHoursAndMinutes() {
        #expect(CompactGaugeRow.resetText(now.addingTimeInterval(2 * 3600 + 5 * 60), now: now) == "2h 05m")
    }

    @Test func furtherOutIsAWeekdayAndTime() throws {
        let text = try #require(CompactGaugeRow.resetText(now.addingTimeInterval(3 * 24 * 3600), now: now))
        #expect(text.contains(":"))
        #expect(!text.contains("h "))
    }

    /// User rule, 2026-12-10: a monthly gauge prints its reset as "10/ene/2027" until it is
    /// under seven days away; from there it reads like every other row.
    @Test func aMonthlyGaugePrintsTheDateUntilTheLastSevenDays() throws {
        let reset = now.addingTimeInterval(31 * 24 * 3600)
        let text = try #require(CompactGaugeRow.resetText(reset, monthly: true, now: now))
        #expect(text == ResetCaption.monthlyDate(reset, now: now))
        let parts = text.split(separator: "/")
        #expect(parts.count == 3)
        #expect(parts.first?.count == 2)
        #expect(parts.last?.count == 4)

        // Seven days and a few minutes: still the date. Just under seven days: the weekday.
        let atSeven = now.addingTimeInterval(7 * 24 * 3600 + 300)
        let atSevenText = try #require(CompactGaugeRow.resetText(atSeven, monthly: true, now: now))
        #expect(atSevenText.contains("/"))
        let near = try #require(CompactGaugeRow.resetText(now.addingTimeInterval(7 * 24 * 3600 - 300), monthly: true, now: now))
        #expect(near.contains(":"))
        #expect(!near.contains("/"))
        #expect(CompactGaugeRow.resetText(now.addingTimeInterval(2 * 3600 + 5 * 60), monthly: true, now: now) == "2h 05m")
    }

    /// Day and year are fixed digits; the month is the language's short name, lowercase, no dot.
    @Test func theMonthIsTheLanguagesShortName() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let reset = calendar.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 12))!
        let before = reset.addingTimeInterval(-20 * 24 * 3600)
        #expect(ResetCaption.monthlyDate(reset, now: before, locale: Locale(identifier: "es_ES")) == "10/ene/2027")
        #expect(ResetCaption.monthlyDate(reset, now: before, locale: Locale(identifier: "en_US")) == "10/jan/2027")
    }

    /// Every other row keeps the weekday and time, however far its reset is.
    @Test func otherGaugesNeverPrintADate() throws {
        let text = try #require(CompactGaugeRow.resetText(now.addingTimeInterval(31 * 24 * 3600), now: now))
        #expect(!text.contains("/"))
        #expect(ResetCaption.monthlyDate(now.addingTimeInterval(6 * 24 * 3600), now: now) == nil)
    }

    @Test func nothingForAPastMissingOrUnstartedWindow() {
        #expect(CompactGaugeRow.resetText(nil, now: now) == nil)
        #expect(CompactGaugeRow.resetText(now.addingTimeInterval(-60), now: now) == nil)
        #expect(CompactGaugeRow.resetText(now.addingTimeInterval(5 * 3600), now: now) == nil)
        #expect(CompactGaugeRow.resetText(now.addingTimeInterval(7 * 24 * 3600), now: now) == nil)
    }
}

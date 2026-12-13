import Foundation
import Testing
@testable import PlanMonitor

struct ServiceSnapshotTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: JSON writing

    @Test func decimalsUseADotAndDropTrailingZeros() {
        #expect(ServiceJSON.format(0.70, places: 2) == "0.7")
        #expect(ServiceJSON.format(3.0, places: 2) == "3")
        #expect(ServiceJSON.format(29.614, places: 2) == "29.61")
        #expect(ServiceJSON.format(-0.001, places: 2) == "0")
        #expect(ServiceJSON.format(1234567.5, places: 2) == "1234567.5") // never a thousands separator
    }

    @Test func decimalsIgnoreTheLocale() {
        let saved = setlocale(LC_NUMERIC, nil).map { String(cString: $0) }
        setlocale(LC_NUMERIC, "es_ES.UTF-8")
        defer { if let saved { setlocale(LC_NUMERIC, saved) } }
        #expect(ServiceJSON.format(1.25, places: 2) == "1.25")
    }

    @Test func objectsKeepTheirOrderAndOmitNil() {
        let json = ServiceJSON.object([("b", .int(1)), ("skip", nil), ("a", .string("x\"y"))])
        #expect(json.encoded == #"{"b":1,"a":"x\"y"}"#)
    }

    @Test func parsingKeepsIntegerAndStringIDsApart() {
        #expect(ServiceJSON.parse(Data(#"{"id":7}"#.utf8))?["id"] == .int(7))
        #expect(ServiceJSON.parse(Data(#"{"id":"7"}"#.utf8))?["id"] == .string("7"))
        #expect(ServiceJSON.parse(Data(#"{"ok":true}"#.utf8))?["ok"] == .bool(true))
    }

    // MARK: Snapshot

    func claudeLike() -> ServiceProviderReport {
        ServiceProviderReport(
            id: "claude", state: .connected, updated: now.addingTimeInterval(-60), status: .operational, plan: "max",
            windows: [
                ServiceWindow(id: "5h", used: 42.4, resetsAt: now.addingTimeInterval(7200), duration: 5 * 3600, marker: false),
                ServiceWindow(id: "7d", used: 40, resetsAt: now.addingTimeInterval(3.5 * 86_400), duration: 7 * 86_400, marker: true),
            ],
            money: [ServiceMoney(id: "overage", left: 37.5, used: 12.5, limit: 50, currency: "USD")]
        )
    }

    @Test func aWindowCarriesEveryFigure() {
        let json = ServiceSnapshot.window(claudeLike().windows[1], now: now).encoded
        #expect(json == #"{"id":"7d","used":40,"left":60,"resets":1800302400,"ttr":302400,"rate":0.71,"expected":50,"pace":0.8}"#)
    }

    @Test func aWindowWithoutMarkerHasNoExpectedOrPace() {
        let json = ServiceSnapshot.window(claudeLike().windows[0], now: now)
        #expect(json["expected"] == nil)
        #expect(json["pace"] == nil)
        #expect(json["used"] == .int(42))
    }

    @Test func theProviderBlockOmitsWhatIsAbsent() {
        let json = ServiceSnapshot.provider(claudeLike(), now: now)
        #expect(json["stale"] == nil)
        #expect(json["error"] == nil)
        #expect(json["paid"] == nil)
        #expect(json["billing"] == .string("sub_based"))
        #expect(json["avail"]?["now"] == .int(58))
        #expect(json["avail"]?["bind"] == .string("5h"))
        #expect(json["money"] != nil)
    }

    @Test func allCarriesTheRankingWithItsKeys() {
        let paid = ServiceProviderReport(
            id: "openrouter", state: .connected, money: [ServiceMoney(id: "credit", left: 42.5, currency: "USD")]
        )
        let json = ServiceSnapshot.all([claudeLike(), paid], now: now)
        #expect(json["v"] == .int(1))
        #expect(json["rankKeys"] == .array(["id", "now", "slack", "pace", "free", "bind"].map(ServiceJSON.string)))
        #expect(json["rank"] == .array([.array([.string("claude"), .int(58), .int(20), .decimal(0.8, places: 2), .int(7200), .string("5h")])]))
        #expect(json["paid"]?.encoded == #"[["openrouter",42.5,"USD"]]"#)
        #expect(json["providers"]?["openrouter"]?["billing"] == .string("payg_based"))
    }

    /// User rule 2026-12-08: the two tools never mix sub_based and payg_based providers. A sub's own
    /// money (OpenCode's credit) stays in the sub output.
    @Test func subAndPaygNeverMix() {
        let router = ServiceProviderReport(
            id: "openrouter", state: .connected, money: [ServiceMoney(id: "credit", left: 42.5, currency: "USD")]
        )
        let creditOnlySub = ServiceProviderReport(
            id: "opencode", state: .connected, money: [ServiceMoney(id: "credit", left: 9, currency: "USD")]
        )
        let reports = [claudeLike(), router, creditOnlySub]

        let sub = ServiceSnapshot.sub(reports, now: now)
        #expect(sub["billing"] == .string("sub_based"))
        #expect(sub["paid"] == nil)
        #expect(sub["providers"]?["claude"] != nil)
        #expect(sub["providers"]?["opencode"]?["money"] != nil)
        #expect(sub["providers"]?["openrouter"] == nil)

        let payg = ServiceSnapshot.payg(reports, now: now)
        #expect(payg["billing"] == .string("payg_based"))
        #expect(payg["rank"] == nil)
        #expect(payg["paid"]?.encoded == #"[["openrouter",42.5,"USD"]]"#)
        #expect(payg["providers"]?["claude"] == nil)
        #expect(payg["providers"]?["opencode"] == nil)
    }

    /// `get_pace`: over first by how far past the line, under by most room; payg and unmarked windows never appear.
    @Test func paceSplitsOverAndUnder() {
        let week: TimeInterval = 7 * 86_400
        func window(_ id: String, used: Double, hoursIn: Double, marker: Bool = true) -> ServiceWindow {
            ServiceWindow(id: id, used: used, resetsAt: now.addingTimeInterval(week - hoursIn * 3600), duration: week, marker: marker)
        }
        let minimax = ServiceProviderReport(id: "minimax", state: .connected, windows: [window("7d", used: 8, hoursIn: 6)])
        let grok = ServiceProviderReport(id: "grok", state: .connected, windows: [window("7d", used: 65, hoursIn: 84)])
        let codex = ServiceProviderReport(id: "codex", state: .connected, windows: [
            window("7d", used: 10, hoursIn: 84), window("x", used: 90, hoursIn: 1, marker: false),
        ])
        let router = ServiceProviderReport(id: "openrouter", state: .connected, money: [ServiceMoney(id: "credit", left: 5)])
        let json = ServiceSnapshot.pace([minimax, grok, codex, router], now: now)
        guard case .array(let over) = json["over"], case .array(let under) = json["under"] else { Issue.record("shape"); return }
        #expect(over.count == 2)
        #expect(over.first?.encoded.hasPrefix(#"["grok","7d",65,50,1.3"#) == true)
        #expect(over.last?.encoded.hasPrefix(#"["minimax","7d",8,4,2.24"#) == true)
        #expect(under.count == 1)
        #expect(under.first?.encoded.hasPrefix(#"["codex","7d",10,50,0.2"#) == true)
        #expect(json["paceKeys"] == .array(ServiceSnapshot.paceKeys.map(ServiceJSON.string)))
        let windowJSON = ServiceSnapshot.window(minimax.windows[0], now: now)
        #expect(windowJSON["over"] == .bool(true))
        // 7 hours ahead of the line is near it; 25 hours ahead is not; 67 hours behind is well short.
        #expect(json["requests"]?.encoded == #"{"minimax":"SOME","grok":"NONE","codex":"ANY"}"#)
    }

    /// `get_pace`'s `requests` (user rule 2026-12-10): NONE more than 8 hours ahead of the white
    /// line, SOME within 8 hours of it, ANY more than 8 hours behind — weekly and monthly windows
    /// only; the plan's word is its worst window's.
    @Test func requestsFollowTheWhiteLine() {
        let month: TimeInterval = 30 * 86_400
        func window(_ id: String, used: Double, hoursIn: Double, duration: TimeInterval = 7 * 86_400, marker: Bool = true) -> ServiceWindow {
            ServiceWindow(id: id, used: used, resetsAt: now.addingTimeInterval(duration - hoursIn * 3600), duration: duration, marker: marker)
        }
        func plan(_ id: String, _ windows: [ServiceWindow], state: ServiceState = .connected) -> ServiceProviderReport {
            ServiceProviderReport(id: id, state: state, windows: windows, billing: .sub)
        }
        let reports = [
            plan("short", [window("7d", used: 20, hoursIn: 84)]),
            plan("nearUnder", [window("7d", used: 47, hoursIn: 84)]),
            plan("nearOver", [window("7d", used: 54, hoursIn: 84)]),
            plan("past", [window("7d", used: 65, hoursIn: 84)]),
            // The line is at 50%: it was at 45.2% 8 hours ago and will be at 54.8% in 8 hours.
            plan("tenHoursAhead", [window("7d", used: 56, hoursIn: 84)]),
            plan("tenHoursBehind", [window("7d", used: 44, hoursIn: 84)]),
            // A 5-hour window is not judged against its line, only when used up.
            plan("fiveHourBurst", [window("7d", used: 20, hoursIn: 84), window("5h", used: 95, hoursIn: 1, duration: 5 * 3600)]),
            // The extremes: the band is the window's first 16 hours (9.5% of a week), then its last 16.
            plan("fresh", [window("7d", used: 0, hoursIn: 2)]),
            plan("freshUsed", [window("7d", used: 5, hoursIn: 2)]),
            plan("freshBurst", [window("7d", used: 12, hoursIn: 2)]),
            plan("lastHours", [window("7d", used: 85, hoursIn: 164)]),
            plan("lastHoursAhead", [window("7d", used: 99, hoursIn: 162)]),
            // The month decides when its week has room.
            plan("monthPast", [window("7d", used: 20, hoursIn: 84), window("month", used: 80, hoursIn: 360, duration: month)]),
            // No white line: counts only once used up.
            plan("unmarkedHigh", [window("7d", used: 20, hoursIn: 84), window("5h", used: 97, hoursIn: 1, duration: 5 * 3600, marker: false)]),
            plan("usedUp", [window("7d", used: 20, hoursIn: 84), window("5h", used: 100, hoursIn: 1, duration: 5 * 3600, marker: false)]),
            // Used up beats "near the line".
            plan("fullNearLine", [window("7d", used: 100, hoursIn: 165)]),
            // Nothing to judge: absent.
            plan("noLine", [window("5h", used: 50, hoursIn: 1, duration: 5 * 3600, marker: false)]),
            plan("signedOut", [window("7d", used: 20, hoursIn: 84)], state: .signedOut),
            ServiceProviderReport(id: "openrouter", state: .connected, money: [ServiceMoney(id: "credit", left: 5)]),
        ]
        let json = ServiceSnapshot.pace(reports, now: now)
        #expect(json["requests"]?.encoded == #"{"short":"ANY","nearUnder":"SOME","nearOver":"SOME","past":"NONE","tenHoursAhead":"NONE","tenHoursBehind":"ANY","fiveHourBurst":"ANY","fresh":"ANY","freshUsed":"SOME","freshBurst":"NONE","lastHours":"ANY","lastHoursAhead":"SOME","monthPast":"NONE","unmarkedHigh":"ANY","usedUp":"NONE","fullNearLine":"NONE"}"#)
        #expect(ServicePace.requests([], now: now) == nil)
    }

    /// The user's own reading of a real dropdown (2026-12-10): used % and white line % of each
    /// plan's windows, and the word they expect. Alibaba — 8% with the line at 3% — "is a clear NONE".
    @Test func requestsMatchTheUsersReading() {
        let week: TimeInterval = 7 * 86_400
        func window(_ id: String, used: Double, line: Double, duration: TimeInterval) -> ServiceWindow {
            ServiceWindow(id: id, used: used, resetsAt: now.addingTimeInterval(duration * (1 - line / 100)), duration: duration, marker: true)
        }
        func plan(_ id: String, _ windows: [ServiceWindow]) -> ServiceProviderReport {
            ServiceProviderReport(id: id, state: .connected, windows: windows, billing: .sub)
        }
        let reports = [
            plan("claude", [window("7d", used: 63, line: 91.7, duration: week), window("7d_scoped", used: 62, line: 91.7, duration: week)]),
            plan("codex", [window("7d", used: 17, line: 15.3, duration: week)]),
            plan("grok", [window("7d", used: 100, line: 70.5, duration: week)]),
            plan("opencodego", [
                window("5h", used: 0, line: 30, duration: 5 * 3600), window("7d", used: 45, line: 51, duration: week),
                window("month", used: 39, line: 59.7, duration: 30 * 86_400),
            ]),
            plan("googleai", [window("5h", used: 9, line: 37.7, duration: 5 * 3600), window("7d", used: 51, line: 65.6, duration: week)]),
            plan("minimax", [window("5h", used: 0, line: 1.4, duration: 5 * 3600), window("7d", used: 99, line: 29.9, duration: week)]),
            plan("alibaba", [window("month", used: 8, line: 2.9, duration: 31 * 86_400)]),
        ]
        let json = ServiceSnapshot.pace(reports, now: now)
        #expect(json["requests"]?.encoded == #"{"claude":"ANY","codex":"SOME","grok":"NONE","opencodego":"ANY","googleai":"ANY","minimax":"NONE","alibaba":"NONE"}"#)
        // Still NONE with fewer points between bar and line: 8 hours of a month are 1.1 points.
        let early = plan("alibaba", [window("month", used: 4, line: 1.4, duration: 31 * 86_400)])
        #expect(ServicePace.requests(early.windows, now: now) == .zero)
    }

    /// User request 2026-12-10: a plan metering a week and a month is judged on both.
    @Test func weekAndMonthAreJudgedTogether() {
        let week: TimeInterval = 7 * 86_400
        let month: TimeInterval = 30 * 86_400
        func window(_ id: String, used: Double, daysIn: Double, duration: TimeInterval) -> ServiceWindow {
            ServiceWindow(id: id, used: used, resetsAt: now.addingTimeInterval(duration - daysIn * 86_400), duration: duration, marker: true)
        }
        // Week under (20% at half), month over (80% at half) — OpenCode Go's shape.
        let overMonth = ServiceProviderReport(id: "opencode", state: .connected, windows: [
            window("7d", used: 20, daysIn: 3.5, duration: week), window("month", used: 80, daysIn: 15, duration: month),
        ])
        // Week under, month under.
        let calm = ServiceProviderReport(id: "other", state: .connected, windows: [
            window("7d", used: 25, daysIn: 3.5, duration: week), window("month", used: 40, daysIn: 15, duration: month),
        ])
        let pace = ServiceSnapshot.pace([overMonth, calm], now: now)
        guard case .array(let over) = pace["over"], case .array(let under) = pace["under"] else { Issue.record("shape"); return }
        #expect(over.count == 1)
        #expect(over.first?.encoded.hasPrefix(#"["opencode","month",80,50,1.6"#) == true)
        // The over-used month takes its week off the under list; the calm plan keeps both.
        #expect(under.count == 2)
        #expect(under.allSatisfy { $0.encoded.hasPrefix(#"["other""#) })
        // The same judgement in one word per plan.
        #expect(pace["requests"]?.encoded == #"{"opencode":"NONE","other":"ANY"}"#)
    }

    @Test func everyProviderHasOneFixedBilling() {
        #expect(ProviderID.ids(.payg) == ["openrouter", "claudeapi"])
        // OpenCode is served under two ids (user rule 2026-12-10), both sub_based.
        #expect(ProviderID.ids(.sub) == ["claude", "codex", "grok", "opencodego", "opencode", "googleai", "minimax", "alibaba"])
        #expect(ProviderID.billing(ofServiceID: "opencodego") == .sub)
        #expect(ProviderID.billing(ofServiceID: "opencode") == .sub)
        #expect(ProviderID.billing(ofServiceID: "openrouter") == .payg)
        #expect(ProviderID.billing(ofServiceID: "nope") == nil)
        #expect(ProviderID(rawValue: "opencodego") == nil)
    }

    @Test func rankRowsKeepTheirShapeWithNull() {
        let row = ServicePace.RankRow(id: "x", availability: .init(now: 10, bind: "5h", free: nil, pace: nil, slack: 10))
        #expect(ServiceSnapshot.rankRow(row).encoded == #"["x",10,10,null,null,"5h"]"#)
    }
}

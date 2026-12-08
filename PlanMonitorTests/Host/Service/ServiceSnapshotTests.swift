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
        #expect(json["avail"]?["now"] == .int(58))
        #expect(json["avail"]?["bind"] == .string("5h"))
        #expect(json["money"] != nil)
    }

    @Test func allCarriesTheRankingWithItsKeys() {
        let paid = ServiceProviderReport(
            id: "openrouter", state: .connected, money: [ServiceMoney(id: "credit", left: 42.5, currency: "USD")], paid: true
        )
        let json = ServiceSnapshot.all([claudeLike(), paid], now: now)
        #expect(json["v"] == .int(1))
        #expect(json["rankKeys"] == .array(["id", "now", "slack", "pace", "free", "bind"].map(ServiceJSON.string)))
        #expect(json["rank"] == .array([.array([.string("claude"), .int(58), .int(20), .decimal(0.8, places: 2), .int(7200), .string("5h")])]))
        #expect(json["paid"]?.encoded == #"[["openrouter",42.5,"USD"]]"#)
        #expect(json["providers"]?["openrouter"]?["paid"] == .bool(true))
    }

    @Test func rankRowsKeepTheirShapeWithNull() {
        let row = ServicePace.RankRow(id: "x", availability: .init(now: 10, bind: "5h", free: nil, pace: nil, slack: 10))
        #expect(ServiceSnapshot.rankRow(row).encoded == #"["x",10,10,null,null,"5h"]"#)
    }
}

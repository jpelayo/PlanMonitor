import Foundation
import Testing
@testable import PlanMonitor

/// Token Plan payloads. `remains` is the user's own reply of 2026-12-08, verbatim; no real key
/// appears anywhere — `testKey` has the shape and nothing else.
enum MiniMaxFixtures {
    static let testKey = "sk-cp-not-a-real-secret-0123456789abcd"

    static let remains = #"""
    {"model_remains":[{"start_time":1796734366855,"end_time":1796752366855,"remains_time":17999991,"current_interval_total_count":0,"current_interval_usage_count":0,"model_name":"general","current_weekly_total_count":0,"current_weekly_usage_count":0,"weekly_start_time":1796731211022,"weekly_end_time":1797336011022,"weekly_remains_time":601644158,"current_interval_status":1,"current_interval_remaining_percent":100,"current_weekly_status":1,"current_weekly_remaining_percent":96}],"base_resp":{"status_code":0,"status_msg":"success"}}
    """#

    /// The console's `remains_percent` shape: used percentages as strings, counts `-1`.
    static let consoleShape = #"""
    {"model_remains":[{"model_name":"general","end_time":1796749371931,"current_interval_total_count":-1,"current_interval_used_count":-1,"current_interval_used_percent":"12%","current_interval_status":1,"weekly_end_time":1797336011022,"current_weekly_total_count":-1,"current_weekly_used_percent":"1%","current_weekly_status":1}],"base_resp":{"status_code":0,"status_msg":"success"}}
    """#

    /// The older coding-plan shape: counts only, `usage_count` holding what is left.
    static let countsShape = #"""
    {"model_remains":[{"model_name":"general","end_time":1796749371931,"current_interval_total_count":1500,"current_interval_usage_count":1455,"current_interval_status":1}],"base_resp":{"status_code":0,"status_msg":"success"}}
    """#

    /// A wrong key, captured 2026-12-08 (HTTP 200).
    static let refused = #"""
    {"base_resp":{"status_code":1004,"status_msg":"login fail: Please carry the API secret key in the 'Authorization' field of the request header"}}
    """#

    static let exhausted = #"""
    {"model_remains":[{"model_name":"general","end_time":1796752366855,"current_interval_status":2,"current_interval_remaining_percent":0,"weekly_end_time":1797336011022,"current_weekly_status":1,"current_weekly_remaining_percent":40}],"base_resp":{"status_code":0,"status_msg":"success"}}
    """#

    static func decode(_ json: String) throws -> MiniMaxRemainsResponse {
        try JSONDecoder().decode(MiniMaxRemainsResponse.self, from: Data(json.utf8))
    }

    static func usage(_ json: String) throws -> MiniMaxUsage {
        try MiniMaxAPIClient.usage(from: decode(json))
    }
}

private struct MiniMaxTestClient {
    let token: String
    let client: MiniMaxAPIClient

    init(_ token: String, status: Int = 200, json: String = MiniMaxFixtures.remains) {
        self.token = token
        StubURLProtocol.setStub(.init(status: status, body: Data(json.utf8), headers: [:]), for: token)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Case": token]
        self.client = MiniMaxAPIClient(session: URLSession(configuration: config))
    }

    var recorded: [URLRequest] { StubURLProtocol.requests(for: token) }
}

@Suite("MiniMax API")
struct MiniMaxAPITests {
    @Test func theCapturedReplyReadsBothWindows() throws {
        let usage = try MiniMaxFixtures.usage(MiniMaxFixtures.remains)
        let general = try #require(usage.primary)
        #expect(usage.models.count == 1)
        #expect(general.name == "general")
        #expect(general.fiveHour?.usedPercent == 0)
        #expect(general.weekly?.usedPercent == 4)
        #expect(general.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1796752366.855))
        #expect(general.weekly?.resetsAt == Date(timeIntervalSince1970: 1797336011.022))
        #expect(general.fiveHour?.isExhausted == false)
        #expect(usage.worstUsedFraction == 0.04)
    }

    @Test func usedPercentStringsWinAndNegativeCountsAreIgnored() throws {
        let general = try #require(try MiniMaxFixtures.usage(MiniMaxFixtures.consoleShape).primary)
        #expect(general.fiveHour?.usedPercent == 12)
        #expect(general.weekly?.usedPercent == 1)
    }

    /// `usage_count` is what is left: 1455 of 1500 is 3% used.
    @Test func countsReadUsageCountAsRemaining() throws {
        let general = try #require(try MiniMaxFixtures.usage(MiniMaxFixtures.countsShape).primary)
        #expect(abs((general.fiveHour?.usedPercent ?? 0) - 3) < 1e-9)
        #expect(general.weekly == nil)
    }

    @Test func statusTwoIsExhausted() throws {
        let usage = try MiniMaxFixtures.usage(MiniMaxFixtures.exhausted)
        #expect(usage.primary?.fiveHour?.isExhausted == true)
        #expect(usage.primary?.fiveHour?.effectivePercent == 100)
        #expect(usage.isExhausted)
        #expect(usage.worstUsedFraction == 1)
    }

    @Test func code1004IsARefusedKey() {
        #expect(throws: MiniMaxAPIError.unauthorized) { try MiniMaxFixtures.usage(MiniMaxFixtures.refused) }
    }

    @Test func anotherCodeIsTransient() {
        let json = #"{"base_resp":{"status_code":1002,"status_msg":"rate"}}"#
        #expect(throws: MiniMaxAPIError.apiError(code: 1002)) { try MiniMaxFixtures.usage(json) }
        #expect(MiniMaxAPIError.apiError(code: 1002).isTransient)
    }

    @Test func successWithoutWindowsIsNoTokenPlan() {
        let json = #"{"model_remains":[],"base_resp":{"status_code":0,"status_msg":"success"}}"#
        #expect(throws: MiniMaxAPIError.noTokenPlan) { try MiniMaxFixtures.usage(json) }
        #expect(!MiniMaxAPIError.noTokenPlan.isTransient)
    }

    @Test func anOddBodyIsTransient() {
        #expect(throws: MiniMaxAPIError.invalidPayload(reason: "no model_remains")) { try MiniMaxFixtures.usage("{}") }
    }

    @Test func itSendsOneGetWithTheKeyInTheHeaderOnly() async throws {
        let stub = MiniMaxTestClient("minimax-request")
        _ = try await stub.client.fetchUsage(credential: MiniMaxFixtures.testKey)
        let request = try #require(stub.recorded.first)
        #expect(stub.recorded.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.minimax.io/v1/token_plan/remains")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(MiniMaxFixtures.testKey)")
    }

    @Test func http401IsRefusedAnd429RateLimited() async {
        let refused = MiniMaxTestClient("minimax-401", status: 401, json: "{}")
        await #expect(throws: MiniMaxAPIError.unauthorized) {
            try await refused.client.fetchUsage(credential: MiniMaxFixtures.testKey)
        }
        let limited = MiniMaxTestClient("minimax-429", status: 429, json: "{}")
        await #expect(throws: MiniMaxAPIError.rateLimited(retryAfter: nil)) {
            try await limited.client.fetchUsage(credential: MiniMaxFixtures.testKey)
        }
    }

    @Test func aRefusedBodyOverHTTP200Throws() async {
        let stub = MiniMaxTestClient("minimax-1004", json: MiniMaxFixtures.refused)
        await #expect(throws: MiniMaxAPIError.unauthorized) {
            try await stub.client.fetchUsage(credential: MiniMaxFixtures.testKey)
        }
    }
}

@Suite("MiniMax key and usage")
struct MiniMaxKeyAndUsageTests {
    @Test func keyShapeAndPrefix() {
        #expect(MiniMaxAPIKey.looksValid(MiniMaxFixtures.testKey))
        #expect(!MiniMaxAPIKey.looksValid("sk-short"))
        #expect(!MiniMaxAPIKey.looksValid("oc_sk_0123456789ab_not-a-real-secret"))
        #expect(MiniMaxAPIKey.prefix(of: MiniMaxFixtures.testKey) == "sk-cp-…abcd")
    }

    @Test func aChoiceFallsBackToTheOtherWindow() {
        let usage = MiniMaxUsage(models: [
            MiniMaxModelUsage(name: "general", fiveHour: nil, weekly: MiniMaxWindow(usedPercent: 30, resetsAt: nil))
        ])
        #expect(usage.window(preferring: .fiveHour)?.usedPercent == 30)
    }

    @Test func generalIsPrimaryAndWorstSpansPools() {
        let usage = MiniMaxUsage(models: [
            MiniMaxModelUsage(name: "video", fiveHour: nil, weekly: MiniMaxWindow(usedPercent: 80, resetsAt: nil)),
            MiniMaxModelUsage(name: "general", fiveHour: MiniMaxWindow(usedPercent: 10, resetsAt: nil), weekly: nil)
        ])
        #expect(usage.primary?.name == "general")
        #expect(usage.worstUsedFraction == 0.8)
    }

    @Test func digitsFollowTheGlobalSense() {
        let usage = MiniMaxDemoSnapshot.snapshot().usage
        #expect(MiniMaxMenuBarDigits.resolve(display: .fiveHour, usage: usage, showRemainingPercent: false).text == "27%")
        #expect(MiniMaxMenuBarDigits.resolve(display: .fiveHour, usage: usage, showRemainingPercent: true).text == "73%")
        #expect(MiniMaxMenuBarDigits.resolve(display: .weekly, usage: usage, showRemainingPercent: false).text == "44%")
        #expect(MiniMaxMenuBarDigits.resolve(display: .weekly, usage: nil, showRemainingPercent: false).text == nil)
    }

    @Test func ringFillsWithWhatIsLeft() {
        let snapshot = MiniMaxDemoSnapshot.snapshot()
        #expect(MiniMaxRingSource.off.fill(for: snapshot) == nil)
        #expect(MiniMaxRingSource.fiveHour.fill(for: snapshot) == MenuBarUsageRing.quantise(0.73))
    }
}

@Suite("MiniMax store and demo")
@MainActor
struct MiniMaxStoreAndDemoTests {
    @Test func theSnapshotRoundTripsAndIsProviderScoped() {
        withDefaults { defaults in
            let store = MiniMaxSnapshotStore(defaults: defaults)
            let snapshot = MiniMaxDemoSnapshot.snapshot(now: Date(timeIntervalSince1970: 1_800_000_000))
            store.save(snapshot: snapshot, lastUpdated: Date(timeIntervalSince1970: 1_800_000_000))
            #expect(store.load()?.snapshot == snapshot)
            store.save(snapshot: .empty, lastUpdated: Date())
            #expect(store.load() == nil)
        }
    }

    @Test func theKeyLivesInItsOwnAccount() async throws {
        let secure = InMemorySecureStore()
        let store = MiniMaxCredentialStore(secureStore: secure)
        try await store.save(MiniMaxAPIKey(key: MiniMaxFixtures.testKey))
        #expect(MiniMaxCredentialStore.account == "minimax.apiKey")
        #expect(try await MiniMaxCredentialStore(secureStore: secure).load()?.key == MiniMaxFixtures.testKey)
        await store.clear()
        #expect(try await MiniMaxCredentialStore(secureStore: secure).load() == nil)
    }

    @Test func demoIsConnectedWithBothWindows() {
        withDefaults { defaults in
            let viewModel = MiniMaxViewModel(secureStore: InMemorySecureStore(), defaults: defaults)
            viewModel.enterDemo()
            #expect(viewModel.isDemoMode)
            #expect(viewModel.connectionState == .connected(keyPrefix: MiniMaxDemoSnapshot.keyPrefix))
            let report = viewModel.serviceReport(id: "minimax")
            #expect(report.state == .connected)
            #expect(report.windows.map(\.id) == ["5h", "7d"])
            #expect(report.windows.filter { !$0.marker }.isEmpty)
            #expect(report.money.isEmpty && !report.paid)
        }
    }

    /// A refused key shows no figures — not in the dropdown, not on the bar.
    @Test func aRefusedKeyShowsNoFigures() {
        let label = MiniMaxMenuBarLabel.make(
            snapshot: MiniMaxDemoSnapshot.snapshot(),
            connectionState: .invalidKey(keyPrefix: "sk-cp-…abcd", reason: "refused"),
            display: .fiveHour,
            showRemainingPercent: false,
            ringFill: nil,
            font: MenuBarLabel.defaultFont
        )
        #expect(label.text == nil)
        #expect(label.symbolTint == MiniMaxSeverity.normal.iconTint)
    }
}

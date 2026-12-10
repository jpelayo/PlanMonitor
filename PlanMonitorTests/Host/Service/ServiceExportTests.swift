import Foundation
import Testing
@testable import PlanMonitor

/// Every provider in demo mode, collected and served through both transports. Demo mode is where
/// the identities live in-app (emails, key labels, key names, the org name, a key prefix), so it is
/// the honest place to prove none of them reaches the JSON.
@MainActor
struct ServiceExportTests {
    struct Fixture {
        let collector: ServiceReportCollector
    }

    func withDemo(_ body: (ServiceReportCollector) async throws -> Void) async rethrows {
        try await withDefaultsAsync { defaults in
            let store = InMemorySecureStore()
            let claude = ClaudeUsageViewModel(secureStore: store, defaults: defaults)
            let codex = CodexUsageViewModel(secureStore: store, defaults: defaults)
            let grok = GrokUsageViewModel(secureStore: store, defaults: defaults)
            let openRouter = OpenRouterBudgetViewModel(secureStore: store, defaults: defaults)
            let claudeAPI = ClaudePlatformViewModel(secureStore: store, defaults: defaults)
            let openCode = OpenCodeViewModel(secureStore: store, defaults: defaults)
            let googleAI = GoogleAIViewModel(defaults: defaults, runner: FakeGoogleAIRunner())
            let miniMax = MiniMaxViewModel(secureStore: store, defaults: defaults)
            let alibaba = AlibabaViewModel(defaults: defaults, runner: FakeAlibabaRunner())
            let enabled = EnabledProviders(defaults: defaults)
            for provider in ProviderID.allCases { enabled.set(provider, enabled: true) }
            claude.enterDemo(); codex.enterDemo(); grok.enterDemo(); openRouter.enterDemo()
            claudeAPI.enterDemo(); openCode.enterDemo(); googleAI.enterDemo(); miniMax.enterDemo()
            alibaba.enterDemo()
            let collector = ServiceReportCollector(
                providers: enabled, claude: claude, codex: codex, grok: grok, openRouter: openRouter,
                claudeAPI: claudeAPI, openCode: openCode, googleAI: googleAI, miniMax: miniMax, alibaba: alibaba
            )
            try await body(collector)
        }
    }

    /// What must never leave the app, as the demo data spells it.
    static let secrets = [
        "@",                                   // any email (demo@example.com, the Claude-API identity)
        "sk-or",                               // OpenRouter key labels
        "Production Key", "CI Key", "Scratch Key", // OpenRouter key names (user text)
        "Demo Organization",                   // Claude-API org name
        OpenCodeDemoSnapshot.keyPrefix,        // OpenCode key prefix
        "oc_sk",
        MiniMaxDemoSnapshot.keyPrefix,         // MiniMax key prefix
        "sk-cp",
    ]

    @Test func everyDemoProviderIsConnectedAndServed() async {
        await withDemo { collector in
            let dataset = collector.dataset()
            #expect(dataset.reports.map(\.id) == ProviderID.allServiceIDs)
            #expect(dataset.known == ProviderID.allServiceIDs)
            for report in dataset.reports {
                #expect(report.state == .connected, "\(report.id) is \(report.state)")
            }
            let json = ServiceSnapshot.all(dataset.reports, now: dataset.now)
            guard case .array(let rank) = json["rank"] else { Issue.record("no rank"); return }
            #expect(!rank.isEmpty)
            #expect(json["paid"] != nil)
        }
    }

    /// User rule 2026-12-10: the Go subscription's limits are `opencodego`; `opencode` keeps only
    /// the credit, which OpenCode Go and OpenCode Zen share.
    @Test func openCodeIsServedAsItsGoLimitsAndItsCredit() async throws {
        try await withDemo { collector in
            let dataset = collector.dataset()
            let ids = dataset.reports.map(\.id)
            let goIndex = try #require(ids.firstIndex(of: "opencodego"))
            #expect(ids[goIndex + 1] == "opencode")
            let go = dataset.reports[goIndex]
            let credit = dataset.reports[goIndex + 1]

            #expect(go.windows.map(\.id) == ["5h", "7d", "month"])
            #expect(go.money.isEmpty)
            #expect(go.billing == .sub)
            #expect(credit.windows.isEmpty)
            #expect(credit.money.map(\.id) == ["credit"])
            #expect(credit.billing == .sub)
            #expect(credit.sessionSeconds == nil)
            // One key, one poll: the same state and freshness on both.
            #expect(go.state == credit.state)
            #expect(go.updated == credit.updated)
            #expect(go.stale == credit.stale)

            // Everything built from windows names the Go plan; the credit is never ranked or paced.
            let all = ServiceSnapshot.all(dataset.reports, now: dataset.now)
            guard case .array(let rank) = all["rank"] else { Issue.record("no rank"); return }
            let ranked = rank.compactMap { row -> String? in
                guard case .array(let cells) = row else { return nil }
                return cells.first?.stringValue
            }
            #expect(ranked.contains("opencodego"))
            #expect(!ranked.contains("opencode"))
            #expect(all["providers"]?["opencodego"]?["windows"] != nil)
            #expect(all["providers"]?["opencodego"]?["money"] == nil)
            #expect(all["providers"]?["opencode"]?["money"] != nil)
            #expect(all["providers"]?["opencode"]?["windows"] == nil)
            #expect(all["providers"]?["opencode"]?["avail"] == nil)

            let paceText = ServiceSnapshot.pace(dataset.reports, now: dataset.now).encoded
            let weeklyText = ServiceSnapshot.weeklyPace(dataset.reports, now: dataset.now).encoded
            #expect(!paceText.contains(#""opencode""#))
            #expect(!weeklyText.contains(#""opencode""#))

            // The credit stays sub_based: never in the payg output.
            let payg = ServiceSnapshot.payg(dataset.reports, now: dataset.now)
            #expect(payg["providers"]?["opencode"] == nil)
            #expect(payg["providers"]?["opencodego"] == nil)
        }
    }

    @Test func noSecretReachesEitherTransport() async {
        await withDemo { collector in
            let source = collector.source
            let rpc = await ServiceRouter(endpoint: .rpc, token: "t", appVersion: "1", data: source).respond(to: ServiceHTTPRequest(
                method: "GET", path: "/v1/status", version: "HTTP/1.1",
                headers: [(name: "authorization", value: "Bearer t")], body: Data()
            ))
            var responses = [rpc]
            for tool in ["get_sub_usage", "get_payg_usage"] {
                responses.append(await ServiceRouter(endpoint: .mcp, token: "t", appVersion: "1", data: source).respond(to: ServiceHTTPRequest(
                    method: "POST", path: "/mcp", version: "HTTP/1.1",
                    headers: [(name: "authorization", value: "Bearer t")],
                    body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(tool)"}}"#.utf8)
                )))
            }
            #expect(responses.allSatisfy { $0.status == 200 })
            for response in responses {
                let text = String(decoding: response.body, as: UTF8.self)
                for secret in Self.secrets {
                    #expect(!text.contains(secret), "found \(secret)")
                }
            }
        }
    }

    @Test func exportedExpectedMatchesEachDropdownMarker() async {
        await withDemo { collector in
            let dataset = collector.dataset()
            for report in dataset.reports {
                for window in report.windows where window.marker {
                    let marker = UsageWindowKind.elapsedFraction(resetsAt: window.resetsAt, duration: window.duration, now: dataset.now)
                    #expect(ServicePace.expectedFraction(window, now: dataset.now) == marker, "\(report.id)/\(window.id)")
                }
            }
        }
    }

    @Test func aDisabledProviderIsAbsent() async {
        await withDefaultsAsync { defaults in
            let store = InMemorySecureStore()
            let enabled = EnabledProviders(defaults: defaults)
            for provider in ProviderID.allCases { enabled.set(provider, enabled: provider == .claude) }
            let collector = ServiceReportCollector(
                providers: enabled,
                claude: ClaudeUsageViewModel(secureStore: store, defaults: defaults),
                codex: CodexUsageViewModel(secureStore: store, defaults: defaults),
                grok: GrokUsageViewModel(secureStore: store, defaults: defaults),
                openRouter: OpenRouterBudgetViewModel(secureStore: store, defaults: defaults),
                claudeAPI: ClaudePlatformViewModel(secureStore: store, defaults: defaults),
                openCode: OpenCodeViewModel(secureStore: store, defaults: defaults),
                googleAI: GoogleAIViewModel(defaults: defaults, runner: FakeGoogleAIRunner()),
                miniMax: MiniMaxViewModel(secureStore: store, defaults: defaults),
                alibaba: AlibabaViewModel(defaults: defaults, runner: FakeAlibabaRunner())
            )
            #expect(collector.dataset().reports.map(\.id) == ["claude"])
        }
    }
}

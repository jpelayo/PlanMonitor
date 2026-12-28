import Foundation
import Testing
@testable import PlanMonitor

/// The MCP `refresh` tool's logic, on fake providers: nothing is fetched or run.
@Suite("Service refresher")
@MainActor
struct ServiceRefresherTests {

    /// What the fake providers' exports say, changed by their refresh.
    final class Reports {
        var byProvider: [ProviderID: ServiceProviderReport] = [:]

        func set(_ provider: ProviderID, state: ServiceState = .connected, updated: Date? = nil, error: String? = nil) {
            byProvider[provider] = ServiceProviderReport(id: provider.rawValue, state: state, updated: updated, error: error)
        }

        var dataset: ServiceDataset {
            let reports = ProviderID.allCases.flatMap { provider -> [ServiceProviderReport] in
                guard let report = byProvider[provider] else { return [] }
                return provider.serviceIDs.map { id in
                    var copy = report
                    copy.id = id
                    return copy
                }
            }
            return ServiceDataset(reports: reports, known: ProviderID.allServiceIDs, now: Date())
        }
    }

    struct Fixture {
        let reports: Reports
        let spies: [ProviderID: ProviderRuntimeSpy]
        let refresher: ServiceRefresher
    }

    /// The given providers, enabled, connected with old figures, each refresh bringing new ones.
    func make(
        _ providers: [ProviderID], wait: Duration = .seconds(2), quiet: Duration = .seconds(60)
    ) async -> Fixture {
        let reports = Reports()
        var spies: [ProviderID: ProviderRuntimeSpy] = [:]
        for provider in providers {
            reports.set(provider, updated: .distantPast)
            let spy = ProviderRuntimeSpy(id: provider)
            spy.refreshHook = { reports.set(provider, updated: Date()) }
            spies[provider] = spy
        }
        let coordinator = ProviderRuntimeCoordinator(runtimes: Array(spies.values), observeMemoryPressure: false)
        for provider in providers { await coordinator.resume(provider) }
        let refresher = ServiceRefresher(
            coordinator: coordinator, maximumWait: wait, quietPeriod: quiet, settleTime: .milliseconds(60),
            dataset: { reports.dataset }
        )
        return Fixture(reports: reports, spies: spies, refresher: refresher)
    }

    @Test func allEnabledProvidersInOrderWithOpenCodesTwoIds() async {
        let fixture = await make([.opencode, .claude, .googleai])
        let reply = await fixture.refresher.refresh(nil)
        #expect(reply == ServiceRefreshReply(done: ["claude", "opencodego", "opencode", "googleai"]))
        #expect(fixture.spies.values.allSatisfy { $0.refreshCount == 1 })
        #expect(reply.json.encoded == #"{"done":["claude","opencodego","opencode","googleai"],"pending":[],"failed":{},"recent":[]}"#)
    }

    @Test func oneProviderOnly() async {
        let fixture = await make([.claude, .opencode])
        #expect(await fixture.refresher.refresh("opencodego").done == ["opencodego", "opencode"])
        #expect(fixture.spies[.opencode]?.refreshCount == 1)
        #expect(fixture.spies[.claude]?.refreshCount == 0)
        // One key, one refresh: the other id is the same provider.
        #expect(await fixture.refresher.refresh("opencode").recent == ["opencodego", "opencode"])
        #expect(await fixture.refresher.refresh("grok") == ServiceRefreshReply())
    }

    @Test func aSecondCallWithinTheMinuteStartsNothing() async {
        let fixture = await make([.claude])
        #expect(await fixture.refresher.refresh(nil).done == ["claude"])
        #expect(await fixture.refresher.refresh(nil) == ServiceRefreshReply(recent: ["claude"]))
        #expect(fixture.spies[.claude]?.refreshCount == 1)

        let quick = await make([.claude], quiet: .zero)
        _ = await quick.refresher.refresh(nil)
        #expect(await quick.refresher.refresh(nil).done == ["claude"])
        #expect(quick.spies[.claude]?.refreshCount == 2)
    }

    @Test func failuresAreFixedCodes() async {
        let fixture = await make([.claude, .codex, .grok, .minimax])
        let reports = fixture.reports
        fixture.spies[.claude]?.refreshHook = {}                                            // nothing came
        fixture.spies[.codex]?.isDemoMode = true
        fixture.spies[.grok]?.refreshHook = { reports.set(.grok, state: .signedOut) }
        fixture.spies[.minimax]?.refreshHook = { reports.set(.minimax, updated: Date(), error: "failed") }
        let reply = await fixture.refresher.refresh(nil)
        #expect(reply.failed == [
            .init(id: "claude", code: "noAnswer"), .init(id: "codex", code: "demo"),
            .init(id: "grok", code: "signedOut"), .init(id: "minimax", code: "failed"),
        ])
        #expect(reply.done.isEmpty)
        #expect(fixture.spies[.codex]?.refreshCount == 0)
    }

    @Test func aSlowOneIsPendingCarriesOnAndIsToldNextTime() async {
        let fixture = await make([.claude, .grok], wait: .milliseconds(100))
        let reports = fixture.reports
        fixture.spies[.grok]?.refreshHook = {
            try? await Task.sleep(for: .milliseconds(300))
            reports.set(.grok, updated: Date())
        }
        let first = await fixture.refresher.refresh(nil)
        #expect(first == ServiceRefreshReply(done: ["claude"], pending: ["grok"]))
        #expect(await waitUntil { (reports.byProvider[.grok]?.updated ?? .distantPast) > .distantPast })
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await fixture.refresher.refresh("grok").done == ["grok"])
        #expect(await fixture.refresher.refresh("grok").recent == ["grok"])
        #expect(fixture.spies[.grok]?.refreshCount == 1)
    }

    /// A script whose program is slower than every retry: the figures shown are still the old ones.
    @Test func oldFiguresFromAScriptArePendingAndCanBeAskedAgainAtOnce() async {
        let fixture = await make([.googleai])
        fixture.spies[.googleai]?.refreshOutcome = .old
        #expect(await fixture.refresher.refresh(nil).pending == ["googleai"])
        fixture.spies[.googleai]?.refreshOutcome = .new(from: .distantPast)
        #expect(await fixture.refresher.refresh(nil).done == ["googleai"])
        #expect(fixture.spies[.googleai]?.refreshCount == 2)
    }

    /// The first of the two runs moves `updated` too, with old figures: that alone is not `done`.
    @Test func onlyTheLastRunsFiguresCount() async {
        let fixture = await make([.googleai])
        let reports = fixture.reports
        let spy = fixture.spies[.googleai]
        spy?.refreshHook = {
            reports.set(.googleai, updated: Date())                                         // the first run
            spy?.refreshOutcome = .new(from: Date().addingTimeInterval(30))                 // the second has not landed
        }
        #expect(await fixture.refresher.refresh(nil).failed == [.init(id: "googleai", code: "noAnswer")])
    }

    @Test func callersAtTheSameTimeShareOneRefresh() async {
        let fixture = await make([.claude])
        let reports = fixture.reports
        fixture.spies[.claude]?.refreshHook = {
            try? await Task.sleep(for: .milliseconds(100))
            reports.set(.claude, updated: Date())
        }
        async let first = fixture.refresher.refresh(nil)
        async let second = fixture.refresher.refresh("claude")
        let replies = await [first, second]
        #expect(replies.allSatisfy { $0.done == ["claude"] })
        #expect(fixture.spies[.claude]?.refreshCount == 1)
    }

    @Test func aRefreshTheUserStartedIsJoined() async {
        let fixture = await make([.claude])
        let reports = fixture.reports
        let spy = fixture.spies[.claude]
        spy?.isLoading = true
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            reports.set(.claude, updated: Date())
            spy?.isLoading = false
        }
        #expect(await fixture.refresher.refresh(nil).done == ["claude"])
        #expect(spy?.refreshCount == 0)
    }

    @Test func aJoinedRefreshThatBroughtNothingIsFollowedByItsOwn() async {
        let fixture = await make([.claude])
        let spy = fixture.spies[.claude]
        spy?.isLoading = true
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            spy?.isLoading = false
        }
        #expect(await fixture.refresher.refresh(nil).done == ["claude"])
        #expect(spy?.refreshCount == 1)
    }

    /// The real Google AI view model, end to end: old figures first, new ones on the second run.
    @Test func theScriptsDoubleRunEndToEnd() async {
        await withDefaultsAsync { defaults in
            let runner = FakeGoogleAIRunner { $0 == 1 ? GoogleAIRefreshTests.old() : GoogleAIRefreshTests.new() }
            let viewModel = GoogleAIViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            let coordinator = ProviderRuntimeCoordinator(runtimes: [viewModel], observeMemoryPressure: false)
            await coordinator.resume(.googleai)
            #expect(await waitUntil { runner.runs == 1 })
            let refresher = ServiceRefresher(coordinator: coordinator, settleTime: .milliseconds(200)) {
                ServiceDataset(reports: [viewModel.serviceReport(id: "googleai")], known: ProviderID.allServiceIDs, now: Date())
            }
            #expect(await refresher.refresh("googleai").done == ["googleai"])
            await viewModel.suspend()
        }
    }
}

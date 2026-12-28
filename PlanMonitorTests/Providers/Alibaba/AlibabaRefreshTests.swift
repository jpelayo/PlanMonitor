import Foundation
import Testing
@testable import PlanMonitor

/// The manual Refresh's double run, with a script that says when its figures were read (v2).
@Suite("Alibaba manual refresh")
struct AlibabaRefreshTests {
    private func poller(_ runner: FakeAlibabaRunner) -> AlibabaPollingService {
        AlibabaPollingService(runner: runner, collectDelay: 0, retryDelay: 0)
    }

    nonisolated static func old() -> AlibabaScriptRun { .init(result: .success(AlibabaFixtures.reply), readAt: .distantPast) }
    nonisolated static func new() -> AlibabaScriptRun { .init(result: .success(AlibabaFixtures.reply), readAt: Date().addingTimeInterval(1)) }

    private func isNew(_ outcome: ManualRefreshOutcome) -> Bool {
        if case .new = outcome { return true }
        return false
    }

    @Test func theSecondRunBringsTheNewFigures() async {
        let runner = FakeAlibabaRunner { $0 == 1 ? Self.old() : Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 2)
    }

    @Test func aSlowBlIsAskedAgain() async {
        let runner = FakeAlibabaRunner { $0 < 4 ? Self.old() : Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 4)
    }

    @Test func threeRetriesAndThenItSaysTheFiguresAreOld() async {
        let runner = FakeAlibabaRunner { _ in Self.old() }
        #expect(await poller(runner).refreshNow() == .old)
        #expect(runner.runs == 5)
    }

    @Test func aFirstRunThatIsAlreadyNewIsTheOnlyOne() async {
        let runner = FakeAlibabaRunner { _ in Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 1)
    }

    @Test func anOlderScriptGetsExactlyTwoRuns() async {
        let runner = FakeAlibabaRunner()
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 2)
    }

    @Test func aNewFailureIsAFailure() async {
        let runner = FakeAlibabaRunner {
            $0 == 1 ? Self.old() : .init(result: .failure(.blFailed(exit: 1)), readAt: Date().addingTimeInterval(1))
        }
        #expect(await poller(runner).refreshNow() == .failed)
        #expect(runner.runs == 2)
    }

    /// It used to give up, so the press did nothing.
    @Test func aPollAlreadyRunningIsWaitedFor() async {
        let runner = FakeAlibabaRunner(delay: .milliseconds(100))
        let service = poller(runner)
        await service.start()
        #expect(await waitUntil { runner.runs == 1 })
        #expect(isNew(await service.refreshNow()))
        #expect(runner.runs == 3)
        await service.stop()
    }

    @Test func theScriptsLineIsRead() {
        let line = Data("PLANMONITOR_READ_AT 1798012345.250000000\n".utf8)
        #expect(AlibabaScript.readAt(inErrorOutput: line) == Date(timeIntervalSince1970: 1_798_012_345.25))
        #expect(AlibabaScript.readAt(inErrorOutput: Data()) == nil)
        #expect(AlibabaScript.readAt(inErrorOutput: Data("PLANMONITOR_READ_AT \n".utf8)) == nil)
    }

    @Test func theScriptSaysItBeforeEveryAnswer() {
        // Both branches answer through `answer()`, so once is enough.
        let said = AlibabaScript.contents.components(separatedBy: #"echo "PLANMONITOR_READ_AT $(/usr/bin/stat -f %Fm "$CACHE/status" 2>/dev/null)" >&2"#).count - 1
        #expect(said == 1)
        #expect(AlibabaScript.version == 3)
    }

    /// Raising the version must not take the figures away from the Service until the reinstall.
    @Test @MainActor func anOutdatedScriptStillServesItsFigures() async {
        await withDefaultsAsync { defaults in
            let runner = FakeAlibabaRunner(state: .outdated(found: 1))
            let viewModel = AlibabaViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            await viewModel.refreshUsage()
            #expect(await waitUntil { !viewModel.usage.isEmpty })
            let report = viewModel.serviceReport(id: "alibaba")
            #expect(report.state == .connected)
            #expect(report.error == nil)
            #expect(!report.windows.isEmpty)
        }
    }
}

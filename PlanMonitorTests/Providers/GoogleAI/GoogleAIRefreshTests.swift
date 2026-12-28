import Foundation
import Testing
@testable import PlanMonitor

/// The manual Refresh's double run, with a script that says when its figures were read (v3).
@Suite("Google AI manual refresh")
struct GoogleAIRefreshTests {
    private func poller(_ runner: FakeGoogleAIRunner) -> GoogleAIPollingService {
        GoogleAIPollingService(runner: runner, collectDelay: 0, retryDelay: 0)
    }

    nonisolated static func old() -> GoogleAIScriptRun { .init(result: .success(GoogleAIFixtures.report), readAt: .distantPast) }
    nonisolated static func new() -> GoogleAIScriptRun { .init(result: .success(GoogleAIFixtures.report), readAt: Date().addingTimeInterval(1)) }

    private func isNew(_ outcome: ManualRefreshOutcome) -> Bool {
        if case .new = outcome { return true }
        return false
    }

    @Test func theSecondRunBringsTheNewFigures() async {
        let runner = FakeGoogleAIRunner { $0 == 1 ? Self.old() : Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 2)
    }

    @Test func aSlowAgyIsAskedAgain() async {
        let runner = FakeGoogleAIRunner { $0 < 4 ? Self.old() : Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 4)
    }

    @Test func threeRetriesAndThenItSaysTheFiguresAreOld() async {
        let runner = FakeGoogleAIRunner { _ in Self.old() }
        #expect(await poller(runner).refreshNow() == .old)
        #expect(runner.runs == 5)
    }

    @Test func aFirstRunThatIsAlreadyNewIsTheOnlyOne() async {
        let runner = FakeGoogleAIRunner { _ in Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 1)
    }

    @Test func anOlderScriptGetsExactlyTwoRuns() async {
        let runner = FakeGoogleAIRunner()
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 2)
    }

    @Test func aNewFailureIsAFailureAndASavedOneIsNot() async {
        let failing = FakeGoogleAIRunner {
            $0 == 1 ? Self.old() : .init(result: .failure(.agyFailed(exit: 1)), readAt: Date().addingTimeInterval(1))
        }
        #expect(await poller(failing).refreshNow() == .failed)
        #expect(failing.runs == 2)

        // The previous run's failure, printed again: agy has not answered this time yet.
        let recovering = FakeGoogleAIRunner {
            $0 == 3 ? Self.new() : .init(result: .failure(.agyFailed(exit: 1)), readAt: .distantPast)
        }
        #expect(isNew(await poller(recovering).refreshNow()))
        #expect(recovering.runs == 3)
    }

    @Test func aSetupStateGetsOneRun() async {
        let runner = FakeGoogleAIRunner(result: .failure(.agyNotFound))
        #expect(await poller(runner).refreshNow() == .failed)
        #expect(runner.runs == 1)
    }

    /// It used to give up, so the press did nothing.
    @Test func aPollAlreadyRunningIsWaitedFor() async {
        let runner = FakeGoogleAIRunner(delay: .milliseconds(100))
        let service = poller(runner)
        await service.start()
        #expect(await waitUntil { runner.runs == 1 })
        #expect(isNew(await service.refreshNow()))
        #expect(runner.runs == 3)
        await service.stop()
    }

    @Test func theScriptsLineIsRead() {
        let line = Data("PLANMONITOR_READ_AT 1798012345.250000000\n".utf8)
        #expect(GoogleAIScript.readAt(inErrorOutput: line) == Date(timeIntervalSince1970: 1_798_012_345.25))
        #expect(GoogleAIScript.readAt(inErrorOutput: Data("noise\nPLANMONITOR_READ_AT 5\n".utf8)) == Date(timeIntervalSince1970: 5))
        #expect(GoogleAIScript.readAt(inErrorOutput: Data()) == nil)
        #expect(GoogleAIScript.readAt(inErrorOutput: Data("PLANMONITOR_READ_AT \n".utf8)) == nil)
        #expect(GoogleAIScript.readAt(inErrorOutput: Data("PLANMONITOR_READ_AT soon\n".utf8)) == nil)
    }

    @Test func theScriptSaysItBeforeEveryAnswer() {
        let said = GoogleAIScript.contents.components(separatedBy: #"echo "PLANMONITOR_READ_AT $(/usr/bin/stat -f %Fm "$CACHE/status" 2>/dev/null)" >&2"#).count - 1
        #expect(said == 1)                                  // every path ends in `answer`
        #expect(GoogleAIScript.version == 4)
    }

    /// Raising the version must not take the figures away from the Service until the reinstall.
    @Test @MainActor func anOutdatedScriptStillServesItsFigures() async {
        await withDefaultsAsync { defaults in
            let runner = FakeGoogleAIRunner(state: .outdated(found: 2))
            let viewModel = GoogleAIViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            await viewModel.refreshUsage()
            #expect(await waitUntil { !viewModel.usage.isEmpty })
            let report = viewModel.serviceReport(id: "googleai")
            #expect(report.state == .connected)
            #expect(report.error == nil)
            #expect(!report.windows.isEmpty)
        }
    }
}

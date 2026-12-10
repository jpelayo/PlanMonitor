import Foundation
import Testing
@testable import PlanMonitor

/// The provider's states, driven by a fake runner: nothing on the machine is ever run.
@Suite("Alibaba view model")
@MainActor
struct AlibabaViewModelTests {

    @Test func noScriptMeansSetupAndNothingRuns() async {
        await withDefaultsAsync { defaults in
            let runner = FakeAlibabaRunner(state: .notInstalled)
            let viewModel = AlibabaViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            await viewModel.resume()
            #expect(await waitUntil { viewModel.lastError == .scriptMissing })
            #expect(viewModel.needsSetup)
            #expect(!viewModel.showsUsage)
            #expect(viewModel.setupProblem == nil)
            #expect(runner.runs == 0)
            await viewModel.suspend()
        }
    }

    @Test func aGoodRunShowsTheFiguresAndPersistsThem() async {
        await withDefaultsAsync { defaults in
            let viewModel = AlibabaViewModel(defaults: defaults, runner: FakeAlibabaRunner())
            await viewModel.resume()
            #expect(await waitUntil { !viewModel.usage.isEmpty })
            #expect(viewModel.showsUsage)
            #expect(!viewModel.needsSetup)
            #expect(viewModel.usage.windows.first?.creditsText == "1247.57 / 80000")
            #expect(AlibabaSnapshotStore(defaults: defaults).load()?.usage == viewModel.usage)
            await viewModel.suspend()
        }
    }

    @Test func aSignedOutBlHidesTheGaugesWithItsLine() async {
        await withDefaultsAsync { defaults in
            let runner = FakeAlibabaRunner()
            let viewModel = AlibabaViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            await viewModel.resume()
            #expect(await waitUntil { !viewModel.usage.isEmpty })

            runner.set(result: .success(AlibabaFixtures.notLogined))
            await viewModel.refreshUsage()
            #expect(await waitUntil { viewModel.lastError == .notSignedIn })
            #expect(viewModel.needsSetup)
            #expect(!viewModel.showsUsage)
            #expect(viewModel.setupProblem == AlibabaRunError.notSignedIn.message)
            #expect(viewModel.errorMessage == nil)
            await viewModel.suspend()
        }
    }

    @Test func aTransientFailureKeepsTheFiguresWithALine() async {
        await withDefaultsAsync { defaults in
            let runner = FakeAlibabaRunner()
            let viewModel = AlibabaViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            await viewModel.resume()
            #expect(await waitUntil { !viewModel.usage.isEmpty })

            runner.set(result: .failure(.blFailed(exit: 1)))
            await viewModel.refreshUsage()
            #expect(await waitUntil { viewModel.lastError == .blFailed(exit: 1) })
            #expect(viewModel.showsUsage)
            #expect(!viewModel.needsSetup)
            #expect(viewModel.errorMessage != nil)
            await viewModel.suspend()
        }
    }

    /// The script answers from its previous run, so a manual Refresh runs it twice.
    @Test func aManualRefreshRunsTheScriptTwice() async {
        await withDefaultsAsync { defaults in
            let runner = FakeAlibabaRunner()
            let viewModel = AlibabaViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            await viewModel.resume()
            #expect(await waitUntil { runner.runs == 1 })
            await viewModel.refreshUsage()
            #expect(runner.runs == 3)
            await viewModel.suspend()
        }
    }

    @Test func noSecondRunForSetupStatesOrATimeout() {
        #expect(AlibabaPollingService.wantsCollect(after: .failure(.blFailed(exit: 1))))
        #expect(!AlibabaPollingService.wantsCollect(after: .failure(.notSignedIn)))
        #expect(!AlibabaPollingService.wantsCollect(after: .failure(.blNotFound)))
        #expect(!AlibabaPollingService.wantsCollect(after: .failure(.timedOut)))
    }

    @Test func aRelaunchShowsThePersistedFiguresAtOnce() async throws {
        try await withDefaultsAsync { defaults in
            let usage = try AlibabaUsageReport.parse(AlibabaFixtures.reply)
            AlibabaSnapshotStore(defaults: defaults).save(usage: usage, lastUpdated: Date())
            let viewModel = AlibabaViewModel(defaults: defaults, runner: FakeAlibabaRunner(result: .failure(.timedOut)))
            await viewModel.resume()
            // The reply's figures, plus the period start the view model decides (`AlibabaPeriodStore`).
            var restored = viewModel.usage
            #expect(restored.windows.first?.periodStart != nil)
            restored.windows[0].periodStart = nil
            #expect(restored == usage)
            await viewModel.suspend()
        }
    }

    @Test func demoShowsFiguresAndPersistsNothing() async {
        await withDefaultsAsync { defaults in
            let runner = FakeAlibabaRunner(state: .notInstalled)
            let viewModel = AlibabaViewModel(defaults: defaults, runner: runner, collectDelay: 0)
            viewModel.enterDemo()
            #expect(viewModel.showsUsage)
            #expect(!viewModel.needsSetup)
            #expect(viewModel.usage.menuBarWindow?.isMonthly == true)
            #expect(AlibabaSnapshotStore(defaults: defaults).load() == nil)
            #expect(runner.runs == 0)
        }
    }

    @Test func activitySignalsAreUsedPercentages() throws {
        let usage = try AlibabaUsageReport.parse(AlibabaFixtures.reply)
        #expect(AlibabaViewModel.activitySignals(for: usage).count == 1)
    }
}

@Suite("Alibaba menu bar")
struct AlibabaMenuBarTests {

    @Test func digitsFollowTheRemainingOrUsedChoice() throws {
        let usage = try AlibabaUsageReport.parse(AlibabaFixtures.team)   // the week is full
        #expect(AlibabaMenuBarDigits.resolve(usage: usage, showRemainingPercent: false).text == "100%")
        #expect(AlibabaMenuBarDigits.resolve(usage: usage, showRemainingPercent: true).text == "0%")
        let monthly = try AlibabaUsageReport.parse(AlibabaFixtures.reply)
        #expect(AlibabaMenuBarDigits.resolve(usage: monthly, showRemainingPercent: false).text == "1%")
        #expect(AlibabaMenuBarDigits.resolve(usage: monthly, showRemainingPercent: true).text == "98%")
    }

    @Test func noDataDrawsNothingNotZero() {
        let resolved = AlibabaMenuBarDigits.resolve(usage: .empty, showRemainingPercent: false)
        #expect(resolved.text == nil)
        #expect(resolved.severityFraction == nil)
    }

    @Test func severityThresholds() {
        #expect(AlibabaSeverity(0.5) == .normal)
        #expect(AlibabaSeverity(0.7) == .warning)
        #expect(AlibabaSeverity(0.95) == .critical)
        #expect(AlibabaSeverity(nil) == .normal)
    }
}

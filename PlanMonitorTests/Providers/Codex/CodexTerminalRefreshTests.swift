import Foundation
import Testing
@testable import PlanMonitor

/// The manual Refresh's double run, with a script that says when its figures were read (v2).
@Suite("Codex terminal manual refresh")
struct CodexTerminalRefreshTests {
    private func poller(_ runner: FakeCodexTerminalRunner) -> CodexTerminalPollingService {
        CodexTerminalPollingService(runner: runner, collectDelay: 0, retryDelay: 0)
    }

    nonisolated static func old() -> CodexTerminalRun { .init(result: .success(CodexTerminalFixtures.reply), readAt: .distantPast) }
    nonisolated static func new() -> CodexTerminalRun { .init(result: .success(CodexTerminalFixtures.reply), readAt: Date().addingTimeInterval(1)) }

    private func isNew(_ outcome: ManualRefreshOutcome?) -> Bool {
        if case .new = outcome { return true }
        return false
    }

    @Test func theSecondRunBringsTheNewFigures() async {
        let runner = FakeCodexTerminalRunner { $0 == 1 ? Self.old() : Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 2)
    }

    @Test func aSlowCodexIsAskedAgain() async {
        let runner = FakeCodexTerminalRunner { $0 < 4 ? Self.old() : Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 4)
    }

    @Test func threeRetriesAndThenItSaysTheFiguresAreOld() async {
        let runner = FakeCodexTerminalRunner { _ in Self.old() }
        #expect(await poller(runner).refreshNow() == .old)
        #expect(runner.runs == 5)
    }

    @Test func aFirstRunThatIsAlreadyNewIsTheOnlyOne() async {
        let runner = FakeCodexTerminalRunner { _ in Self.new() }
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 1)
    }

    @Test func anOlderScriptGetsExactlyTwoRuns() async {
        let runner = FakeCodexTerminalRunner()
        #expect(isNew(await poller(runner).refreshNow()))
        #expect(runner.runs == 2)
    }

    @Test func aNewFailureIsAFailure() async {
        let runner = FakeCodexTerminalRunner {
            $0 == 1 ? Self.old() : .init(result: .failure(.codexFailed(exit: 1)), readAt: Date().addingTimeInterval(1))
        }
        #expect(await poller(runner).refreshNow() == .failed)
        #expect(runner.runs == 2)
    }

    /// It used to give up, so the press did nothing.
    @Test func aPollAlreadyRunningIsWaitedFor() async {
        let runner = FakeCodexTerminalRunner(delay: .milliseconds(100))
        let service = poller(runner)
        await service.start()
        #expect(await waitUntil { runner.runs == 1 })
        #expect(isNew(await service.refreshNow()))
        #expect(runner.runs == 3)
        await service.stop()
    }

    @Test func theScriptsLineIsRead() {
        let line = Data("PLANMONITOR_READ_AT 1798012345.250000000\n".utf8)
        #expect(CodexTerminalScript.readAt(inErrorOutput: line) == Date(timeIntervalSince1970: 1_798_012_345.25))
        #expect(CodexTerminalScript.readAt(inErrorOutput: Data()) == nil)
        #expect(CodexTerminalScript.readAt(inErrorOutput: Data("PLANMONITOR_READ_AT \n".utf8)) == nil)
    }

    @Test func theScriptSaysItBeforeEveryAnswer() {
        let said = CodexTerminalScript.contents.components(separatedBy: #"echo "PLANMONITOR_READ_AT $(/usr/bin/stat -f %Fm "$CACHE/status" 2>/dev/null)" >&2"#).count - 1
        #expect(said == 1)                                  // every path ends in `answer`
        #expect(CodexTerminalScript.version == 3)
    }

    /// v3: npm's launcher needs Node, the program inside its package does not.
    @Test func codexIsFoundHoweverItWasInstalled() {
        let script = CodexTerminalScript.contents
        #expect(script.contains(#""$package/node_modules/@openai/codex-darwin-$cpu/vendor""#))
        #expect(script.contains(#"MORE="$(terminal_path)"; CODEX="$(lookup codex "$MORE")""#))
        #expect(script.contains("save 126 \(CodexTerminalScript.codexCannotStartMarker)"))
    }

    @Test func aCodexThatCannotStartIsASetupState() {
        let exit = NSError(domain: "NSUserScriptTaskErrorDomain", code: 126)
        let stderr = Data("PLANMONITOR_READ_AT 5\n\(CodexTerminalScript.codexCannotStartMarker)\n".utf8)
        #expect(UserUnixTaskCodexTerminalRunner.classify(error: exit, stdout: Data(), stderr: stderr) == .failure(.codexCannotStart))
        #expect(CodexTerminalError.codexCannotStart.needsSetup)
        #expect(!CodexTerminalPollingService.wantsCollect(after: .failure(.codexCannotStart)))
    }
}

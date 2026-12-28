import Foundation
import Testing
@testable import PlanMonitor

/// `codex app-server`'s answer to `account/rateLimits/read` (codex 0.175.0, 2026-12-09), the
/// `"id":2` line the helper script keeps. The account id and the reset credit's id are replaced.
nonisolated enum CodexTerminalFixtures {
    static let reply = Data(#"""
    {"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","limitName":null,"normalModelSlug":null,"primary":{"usedPercent":72,"windowDurationMins":300,"resetsAt":1796856805},"secondary":{"usedPercent":13,"windowDurationMins":10080,"resetsAt":1797423892},"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"individualLimit":null,"spendControlReached":false,"planType":"plus","rateLimitReachedType":null},"rateLimitsByLimitId":{"codex":{"limitId":"codex","limitName":null,"normalModelSlug":null,"primary":{"usedPercent":72,"windowDurationMins":300,"resetsAt":1796856805},"secondary":{"usedPercent":13,"windowDurationMins":10080,"resetsAt":1797423892},"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"individualLimit":null,"spendControlReached":false,"planType":"plus","rateLimitReachedType":null}},"rateLimitResetCredits":{"availableCount":1,"credits":[{"id":"RateLimitResetCredit_0","resetType":"codexRateLimits","status":"available","grantedAt":1795669394,"expiresAt":1798261394,"title":"Full reset (Weekly + 5 hr)","description":"…"}]},"accountId":"00000000-0000-0000-0000-000000000000","rateLimitUpsell":null}}
    """#.utf8)

    /// Another limit id beside `codex`, as a model-scoped bucket would come.
    /// One line, as app-server writes every message.
    static let withModelLimit = Data(#"""
    {"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":"40","windowDurationMins":300,"resetsAt":1796856805},"planType":"team"},"rateLimitsByLimitId":{"codex":{"limitId":"codex"},"gpt-spark":{"limitId":"gpt-spark","limitName":"GPT Spark","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1796856805},"secondary":{"usedPercent":55,"windowDurationMins":10080,"resetsAt":1797423892}}}}}
    """#.utf8)
}

/// Returns whatever it is told to, counting runs; never touches the machine.
nonisolated final class FakeCodexTerminalRunner: CodexTerminalRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: CodexTerminalScriptState
    private var _result: Result<Data, CodexTerminalError>
    private var _runs = 0
    /// Answers run by run (1 is the first), for the tests that care which run brings what.
    private let answer: (@Sendable (Int) -> CodexTerminalRun)?
    private let delay: Duration?

    init(
        state: CodexTerminalScriptState = .installed,
        result: Result<Data, CodexTerminalError> = .success(CodexTerminalFixtures.reply),
        delay: Duration? = nil,
        answer: (@Sendable (Int) -> CodexTerminalRun)? = nil
    ) {
        _state = state
        _result = result
        self.delay = delay
        self.answer = answer
    }

    var runs: Int { lock.withLock { _runs } }

    func set(state: CodexTerminalScriptState? = nil, result: Result<Data, CodexTerminalError>? = nil) {
        lock.withLock {
            if let state { _state = state }
            if let result { _result = result }
        }
    }

    func scriptState() -> CodexTerminalScriptState { lock.withLock { _state } }

    func run(timeout: TimeInterval) async -> CodexTerminalRun {
        let (run, result) = lock.withLock { () -> (Int, Result<Data, CodexTerminalError>) in
            _runs += 1
            return (_runs, _result)
        }
        if let delay { try? await Task.sleep(for: delay) }
        return answer?(run) ?? CodexTerminalRun(result: result)
    }
}

@Suite("Codex terminal reply")
struct CodexTerminalReportTests {

    @Test func theLiveReplyFillsTheTwoNamedWindows() throws {
        let usage = try CodexTerminalReport.parse(CodexTerminalFixtures.reply)
        #expect(usage.fiveHourUtilization == 72)
        #expect(usage.fiveHourResetsAt == Date(timeIntervalSince1970: 1_796_856_805))
        #expect(usage.sevenDayUtilization == 13)
        #expect(usage.sevenDayResetsAt == Date(timeIntervalSince1970: 1_797_423_892))
        #expect(usage.planTier == .pro)                    // plus maps as the web route maps it
        #expect(usage.resetCreditsAvailable == 1)
        #expect(usage.sevenDayOpusUtilization == nil)      // `codex` again under its own id: no extra slot
        #expect(usage.sevenDaySonnetUtilization == nil)
        #expect(usage.prepaidCreditsRemaining == nil)      // no money from the terminal
        #expect(usage.overageEnabled == nil)
        #expect(usage.hasUsageLimits)
    }

    @Test func otherLimitIdsFillTheModelSlots() throws {
        let usage = try CodexTerminalReport.parse(CodexTerminalFixtures.withModelLimit)
        #expect(usage.fiveHourUtilization == 40)           // a string number
        #expect(usage.sevenDayUtilization == nil)
        #expect(usage.sevenDayOpusUtilization == 10)
        #expect(usage.sevenDayOpusName == "GPT Spark")
        #expect(usage.sevenDaySonnetUtilization == 55)
        #expect(usage.sevenDaySonnetName == "GPT Spark")
        #expect(usage.planTier == .team)
    }

    @Test func notificationsAroundTheReplyAreIgnored() throws {
        var data = Data((#"{"id":1,"result":{}}"# + "\n").utf8)
        data.append(Data((#"{"method":"remoteControl/status/changed","params":{}}"# + "\n").utf8))
        data.append(CodexTerminalFixtures.reply)
        #expect(try CodexTerminalReport.parse(data).fiveHourUtilization == 72)
    }

    @Test func aSignInErrorIsNotSignedIn() {
        let reply = Data(#"{"id":2,"error":{"code":-32600,"message":"Not logged in: run codex login"}}"#.utf8)
        #expect(throws: CodexTerminalError.notSignedIn) { try CodexTerminalReport.parse(reply) }
    }

    @Test func otherErrorsAndJunkAreAChangedReply() {
        let other = Data(#"{"id":2,"error":{"code":-32601,"message":"Method not found"}}"#.utf8)
        #expect(throws: CodexTerminalError.reportChanged) { try CodexTerminalReport.parse(other) }
        #expect(throws: CodexTerminalError.reportChanged) { try CodexTerminalReport.parse(Data("{}".utf8)) }
        #expect(throws: CodexTerminalError.reportChanged) { try CodexTerminalReport.parse(Data("not json".utf8)) }
        #expect(throws: CodexTerminalError.reportChanged) {
            try CodexTerminalReport.parse(Data(#"{"id":2,"result":{"rateLimits":{}}}"#.utf8))
        }
    }
}

@Suite("Codex terminal script")
struct CodexTerminalScriptTests {

    @Test func theScriptDeclaresItsVersion() {
        #expect(CodexTerminalScript.installedVersion(of: CodexTerminalScript.contents) == CodexTerminalScript.version)
        #expect(CodexTerminalScript.state(forInstalledText: CodexTerminalScript.contents) == .installed)
        #expect(CodexTerminalScript.state(forInstalledText: nil) == .notInstalled)
        #expect(CodexTerminalScript.state(forInstalledText: "#!/bin/sh\n") == .outdated(found: 0))
    }

    @Test func itSendsTheThreeMessagesAndKeepsOnlyTheReply() {
        let script = CodexTerminalScript.contents
        for message in CodexTerminalScript.messages {
            #expect(script.contains("'\(message)'"))
        }
        #expect(script.contains(#""$CODEX" app-server"#))
        #expect(script.contains(#"/usr/bin/grep '^{"id":2,' "$OUT" > "$CACHE/reply.$$.tmp""#))
        #expect(script.contains(#"while [ "$n" -lt 75 ]; do"#))
        #expect(script.contains(#"BROWSER="$WORK/open""#))
        #expect(script.contains(#""$WORK/xdg-open""#))
        #expect(script.contains("save 127 \(CodexTerminalScript.codexNotFoundMarker)"))
        #expect(script.contains(#"COMMON="$HOME/.local/bin:"#))
        #expect(script.contains("PlanMonitor-codex"))
        #expect(!script.contains("PlanMonitor-agy"))
        #expect(script.contains("printf '%s\\n' \\\n"))
    }

    @Test func classification() {
        let exit = { (code: Int) in NSError(domain: "NSUserScriptTaskErrorDomain", code: code) }
        let reply = CodexTerminalFixtures.reply
        #expect(UserUnixTaskCodexTerminalRunner.classify(error: nil, stdout: reply, stderr: Data()) == .success(reply))
        #expect(UserUnixTaskCodexTerminalRunner.classify(error: exit(1), stdout: reply, stderr: Data()) == .success(reply))
        #expect(UserUnixTaskCodexTerminalRunner.classify(
            error: exit(127), stdout: Data(), stderr: Data("\(CodexTerminalScript.codexNotFoundMarker)\n".utf8)
        ) == .failure(.codexNotFound))
        #expect(UserUnixTaskCodexTerminalRunner.classify(error: exit(1), stdout: Data(), stderr: Data()) == .failure(.codexFailed(exit: 1)))
        #expect(UserUnixTaskCodexTerminalRunner.classify(error: NSError(domain: "Other", code: 2), stdout: Data(), stderr: Data()) == .failure(.launchFailed))
    }

    @Test func noSecondRunForSetupStatesOrATimeout() {
        #expect(CodexTerminalPollingService.wantsCollect(after: .failure(.codexFailed(exit: 1))))
        #expect(!CodexTerminalPollingService.wantsCollect(after: .failure(.notSignedIn)))
        #expect(!CodexTerminalPollingService.wantsCollect(after: .failure(.codexNotFound)))
        #expect(!CodexTerminalPollingService.wantsCollect(after: .failure(.timedOut)))
    }
}

/// The terminal route inside `CodexUsageViewModel`, driven only through its terminal entry points:
/// nothing here signs in on the web or reads WebKit.
@Suite("Codex terminal route")
@MainActor
struct CodexTerminalSourceTests {

    @Test func aWorkingTerminalConnectsWithoutAWebSession() async {
        await withDefaultsAsync { defaults in
            let runner = FakeCodexTerminalRunner()
            let viewModel = CodexUsageViewModel(secureStore: InMemorySecureStore(), defaults: defaults, terminalRunner: runner, terminalCollectDelay: 0)
            await viewModel.testTerminal()
            #expect(await waitUntil { viewModel.terminalHealthy })
            #expect(viewModel.isConnected)
            #expect(viewModel.terminalConnected)
            #expect(!viewModel.authState.isAuthenticated)
            #expect(viewModel.usageSource == .terminal)
            #expect(viewModel.usageData.fiveHourUtilization == 72)
            #expect(viewModel.serviceReport(id: "codex").state == .connected)
            await viewModel.suspend()
        }
    }

    @Test func aSetupErrorWithoutWebIsNotConnected() async {
        await withDefaultsAsync { defaults in
            let runner = FakeCodexTerminalRunner(result: .failure(.codexNotFound))
            let viewModel = CodexUsageViewModel(secureStore: InMemorySecureStore(), defaults: defaults, terminalRunner: runner, terminalCollectDelay: 0)
            await viewModel.testTerminal()
            #expect(await waitUntil { viewModel.terminalError == .codexNotFound })
            #expect(!viewModel.isConnected)
            #expect(viewModel.terminalSetupProblem == CodexTerminalError.codexNotFound.message)
            await viewModel.suspend()
        }
    }

    @Test func aTransientFailureKeepsTheTerminalFiguresWithALine() async {
        await withDefaultsAsync { defaults in
            let runner = FakeCodexTerminalRunner()
            let viewModel = CodexUsageViewModel(secureStore: InMemorySecureStore(), defaults: defaults, terminalRunner: runner, terminalCollectDelay: 0)
            await viewModel.testTerminal()
            #expect(await waitUntil { viewModel.terminalHealthy })

            runner.set(result: .failure(.codexFailed(exit: 1)))
            await viewModel.testTerminal()
            #expect(await waitUntil { viewModel.terminalError == .codexFailed(exit: 1) })
            #expect(viewModel.isConnected)
            #expect(viewModel.usageData.fiveHourUtilization == 72)
            #expect(viewModel.statusMessage == CodexTerminalError.codexFailed(exit: 1).message)
            await viewModel.suspend()
        }
    }

    @Test func noScriptChangesNothing() async {
        await withDefaultsAsync { defaults in
            let runner = FakeCodexTerminalRunner(state: .notInstalled)
            let viewModel = CodexUsageViewModel(secureStore: InMemorySecureStore(), defaults: defaults, terminalRunner: runner, terminalCollectDelay: 0)
            viewModel.refreshTerminalScriptState()
            #expect(viewModel.terminalScriptState == .notInstalled)
            #expect(!viewModel.isConnected)
            #expect(viewModel.usageSource == .web)
            #expect(runner.runs == 0)
        }
    }

    @Test func demoNeverRunsTheTerminal() async {
        await withDefaultsAsync { defaults in
            let runner = FakeCodexTerminalRunner()
            let viewModel = CodexUsageViewModel(secureStore: InMemorySecureStore(), defaults: defaults, terminalRunner: runner, terminalCollectDelay: 0)
            viewModel.enterDemo()
            await viewModel.testTerminal()
            #expect(runner.runs == 0)
            #expect(!viewModel.terminalConnected)
            #expect(viewModel.isConnected)                  // the demo's web state
        }
    }
}

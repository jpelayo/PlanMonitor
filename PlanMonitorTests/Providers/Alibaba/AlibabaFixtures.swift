import Foundation
@testable import PlanMonitor

/// bl 2.21.0's `console call --api zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage --output
/// json`, as read on 2026-12-09 (request ids replaced; no account data is in the reply).
nonisolated enum AlibabaFixtures {
    static let reply = Data(#"""
    {"code":"200","data":{"DataV2":{"ret":["SUCCESS::接口调用成功"],"data":{"msg":"Success.","code":"SUCCESS",
     "data":{"per1MonthPercentage":0.01559463254625,"per1MonthUsedCredits":1247.5706037,"per1MonthTotalCredits":80000,
     "per1MonthResetTime":1799596800000},"requestId":"00000000-0000-0000-0000-000000000000","success":true}},
     "success":true,"httpStatus":200,"errorCode":"","api":"zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage","errorMsg":""},
     "httpStatusCode":"200","requestId":"00000000-0000-0000-0000-000000000000","successResponse":true}
    """#.utf8)

    /// bl with no stored sign-in (exit 3), verbatim.
    static let notSignedIn = Data(#"{"error":{"code":3,"message":"No console access token found.","hint":"Run `bl auth login --oauth`."}}"#.utf8)

    /// The gateway refusing an expired console session.
    static let notLogined = Data(#"""
    {"code":"200","data":{"success":false,"errorCode":"BailianGateway.Login.NotLogined","errorMsg":"not login"}}
    """#.utf8)

    /// Signed in, no Token Plan: a successful reply without figures.
    static let noPlan = Data(#"""
    {"code":"200","data":{"DataV2":{"data":{"code":"SUCCESS","data":{},"success":true}},"success":true,"errorCode":""}}
    """#.utf8)

    /// A team plan: 5-hour and weekly windows besides the month, numbers as strings.
    static let team = Data(#"""
    {"code":"200","data":{"DataV2":{"data":{"code":"SUCCESS","success":true,"data":{
     "per1MonthPercentage":"0.5","per1MonthResetTime":"1799596800000",
     "per5HourPercentage":0.25,"per5HourResetTime":1797000000000,
     "per1WeekPercentage":1.0,"per1WeekResetTime":1797500000000}}},"success":true,"errorCode":""}}
    """#.utf8)
}

/// Returns whatever it is told to, counting runs; never touches the machine.
nonisolated final class FakeAlibabaRunner: AlibabaScriptRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: AlibabaScriptState
    private var _result: Result<Data, AlibabaRunError>
    private var _runs = 0
    /// Answers run by run (1 is the first), for the tests that care which run brings what.
    private let answer: (@Sendable (Int) -> AlibabaScriptRun)?
    private let delay: Duration?

    init(
        state: AlibabaScriptState = .installed,
        result: Result<Data, AlibabaRunError> = .success(AlibabaFixtures.reply),
        delay: Duration? = nil,
        answer: (@Sendable (Int) -> AlibabaScriptRun)? = nil
    ) {
        _state = state
        _result = result
        self.delay = delay
        self.answer = answer
    }

    var runs: Int { lock.withLock { _runs } }

    func set(state: AlibabaScriptState? = nil, result: Result<Data, AlibabaRunError>? = nil) {
        lock.withLock {
            if let state { _state = state }
            if let result { _result = result }
        }
    }

    func scriptState() -> AlibabaScriptState { lock.withLock { _state } }

    func run(timeout: TimeInterval) async -> AlibabaScriptRun {
        let (run, result) = lock.withLock { () -> (Int, Result<Data, AlibabaRunError>) in
            _runs += 1
            return (_runs, _result)
        }
        if let delay { try? await Task.sleep(for: delay) }
        return answer?(run) ?? AlibabaScriptRun(result: result)
    }
}

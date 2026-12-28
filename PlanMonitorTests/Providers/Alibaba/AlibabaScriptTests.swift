import Foundation
import Testing
@testable import PlanMonitor

@Suite("Alibaba helper script")
struct AlibabaScriptTests {

    @Test func theScriptDeclaresItsVersion() {
        #expect(AlibabaScript.installedVersion(of: AlibabaScript.contents) == AlibabaScript.version)
        #expect(AlibabaScript.state(forInstalledText: AlibabaScript.contents) == .installed)
    }

    @Test func absentOlderAndUnmarkedCopiesAreRecognised() {
        #expect(AlibabaScript.state(forInstalledText: nil) == .notInstalled)
        #expect(AlibabaScript.state(forInstalledText: "#!/bin/sh\necho hi\n") == .outdated(found: 0))
        #expect(AlibabaScript.state(forInstalledText: "#!/bin/sh\n# planmonitor-bl-usage v0\n") == .outdated(found: 0))
    }

    @Test func itRunsOnlyTheUsageCallWithEveryGuard() {
        let script = AlibabaScript.contents
        #expect(script.contains(#""$BL" console call --api 'zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage' --data '{}' --output json"#))
        #expect(script.contains("DO_NOT_TRACK=1"))
        #expect(script.contains("NO_UPDATE_NOTIFIER=1"))
        #expect(script.contains(#"BROWSER="$WORK/open""#))
        #expect(script.contains(#""$WORK/xdg-open""#))
        #expect(script.contains("</dev/null"))
        #expect(script.contains("save 127 \(AlibabaScript.blNotFoundMarker)"))
        #expect(script.contains("save 126 \(AlibabaScript.nodeNotFoundMarker)"))
        // However they were installed: the usual folders, then the Terminal's own PATH.
        #expect(script.contains(#"MORE="$(terminal_path)"; BL="$(lookup bl "$MORE")""#))
        #expect(script.contains(#"NODE="$(lookup node "$MORE")""#))
        #expect(script.contains("PlanMonitor-bl"))
        // Never the Google AI cache, and never a sign-in.
        #expect(!script.contains("PlanMonitor-agy"))
        #expect(!script.contains("auth login"))
    }

    @Test func itIsAPOSIXShellScriptWithoutStrayInterpolation() {
        #expect(AlibabaScript.contents.hasPrefix("#!/bin/sh\n# planmonitor-bl-usage v\(AlibabaScript.version)\n"))
        #expect(AlibabaScript.contents.contains("printf '#!/bin/sh\\nexit 1\\n'"))
    }
}

@Suite("Alibaba runner classification")
struct AlibabaRunnerClassifyTests {
    private let exitError = { (code: Int) in NSError(domain: "NSUserScriptTaskErrorDomain", code: code) }

    @Test func aCleanExitHandsStdoutOn() {
        #expect(UserUnixTaskAlibabaRunner.classify(error: nil, stdout: AlibabaFixtures.reply, stderr: Data()) == .success(AlibabaFixtures.reply))
    }

    @Test func aReplyOnStdoutWinsOverTheExitStatus() {
        #expect(UserUnixTaskAlibabaRunner.classify(error: exitError(1), stdout: AlibabaFixtures.reply, stderr: Data()) == .success(AlibabaFixtures.reply))
    }

    @Test func theMarkersNameWhatIsMissing() {
        let bl = Data("\(AlibabaScript.blNotFoundMarker)\n".utf8)
        let node = Data("\(AlibabaScript.nodeNotFoundMarker)\n".utf8)
        #expect(UserUnixTaskAlibabaRunner.classify(error: exitError(127), stdout: Data(), stderr: bl) == .failure(.blNotFound))
        #expect(UserUnixTaskAlibabaRunner.classify(error: exitError(126), stdout: Data(), stderr: node) == .failure(.nodeNotFound))
    }

    @Test func blsErrorObjectOrExit3IsNotSignedIn() {
        #expect(UserUnixTaskAlibabaRunner.classify(error: exitError(3), stdout: AlibabaFixtures.notSignedIn, stderr: Data()) == .failure(.notSignedIn))
        #expect(UserUnixTaskAlibabaRunner.classify(error: exitError(3), stdout: Data(), stderr: Data()) == .failure(.notSignedIn))
    }

    @Test func otherExitsArePassingFailures() {
        #expect(UserUnixTaskAlibabaRunner.classify(error: exitError(1), stdout: Data(), stderr: Data()) == .failure(.blFailed(exit: 1)))
        #expect(UserUnixTaskAlibabaRunner.classify(error: NSError(domain: "Other", code: 9), stdout: Data(), stderr: Data()) == .failure(.launchFailed))
    }
}

import Foundation
import Testing
@testable import PlanMonitor

/// The helper script's text and the version check. The script is never run by the suite.
@Suite("Google AI helper script")
struct GoogleAIScriptTests {

    @Test func theScriptDeclaresItsVersion() {
        #expect(GoogleAIScript.installedVersion(of: GoogleAIScript.contents) == GoogleAIScript.version)
        #expect(GoogleAIScript.state(forInstalledText: GoogleAIScript.contents) == .installed)
    }

    @Test func theScriptOnlyAsksForTheUsageReportWithItsGuards() {
        let text = GoogleAIScript.contents
        #expect(text.hasPrefix("#!/bin/sh\n"))
        #expect(text.contains("-p /usage --output-format json"))
        // CodexBar found agy ignores `1`: only the literal `true` turns auto-update off.
        #expect(text.contains("AGY_CLI_DISABLE_AUTO_UPDATE=true"))
        #expect(text.contains(#"BROWSER="$WORK/open""#))
        #expect(text.contains("save 127 \(GoogleAIScript.agyNotFoundMarker)"))
    }

    /// v4: an agy outside the usual folders is found with the Terminal's own PATH.
    @Test func agyIsFoundHoweverItWasInstalled() {
        let text = GoogleAIScript.contents
        #expect(text.contains(#"AGY="$(lookup agy "$COMMON")""#))
        #expect(text.contains(#"MORE="$(terminal_path)"; AGY="$(lookup agy "$MORE")""#))
        #expect(text.contains("${MORE:+$MORE:}"))
    }

    /// v2: answers from the saved report and refreshes it detached, so the run — and macOS's
    /// ScriptMonitor gear — lasts milliseconds. A v1 copy is outdated.
    @Test func theScriptAnswersFromItsCacheAndRefreshesInTheBackground() {
        let text = GoogleAIScript.contents
        #expect(GoogleAIScript.version >= 2)
        #expect(text.contains(#"CACHE="$HOME/Library/Caches/PlanMonitor-agy""#))
        #expect(text.contains(#"/usr/bin/nohup /bin/sh "$0" --refresh </dev/null >/dev/null 2>&1 &"#))
        #expect(text.contains("-mmin -30"))
        #expect(GoogleAIScript.state(forInstalledText: "#!/bin/sh\n# planmonitor-agy-usage v1\n") == .outdated(found: 1))
    }

    @Test func anOlderOrUnmarkedCopyIsOutdated() {
        #expect(GoogleAIScript.state(forInstalledText: "#!/bin/sh\n# planmonitor-agy-usage v0\n") == .outdated(found: 0))
        #expect(GoogleAIScript.state(forInstalledText: "#!/bin/sh\necho hi\n") == .outdated(found: 0))
        #expect(GoogleAIScript.state(forInstalledText: nil) == .notInstalled)
    }

    @Test func aNewerCopyCountsAsInstalled() {
        #expect(GoogleAIScript.state(forInstalledText: "#!/bin/sh\n# planmonitor-agy-usage v99\n") == .installed)
    }
}

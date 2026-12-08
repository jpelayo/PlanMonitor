import AppKit
import SwiftUI
import Testing
@testable import PlanMonitor

@MainActor
struct SettingsWindowFitterTests {
    @Test func shortContentGetsItsOwnHeight() {
        #expect(SettingsWindowFitter.targetHeight(content: 600.2, visibleScreenHeight: 1000) == 601)
    }

    @Test func tallContentStopsAtSeventyPercentOfTheScreen() {
        #expect(SettingsWindowFitter.targetHeight(content: 2000, visibleScreenHeight: 1000) == 700)
    }

    @Test func neverBelowTheMinimum() {
        #expect(SettingsWindowFitter.targetHeight(content: 100, visibleScreenHeight: 1000) == 420)
        // A tiny screen still gets the minimum, not 70% of it.
        #expect(SettingsWindowFitter.targetHeight(content: 2000, visibleScreenHeight: 400) == 420)
    }

    /// The fitter depends on a grouped `Form` reporting its scroll geometry on macOS; if SwiftUI
    /// stopped doing that the window would silently stay at its ideal height.
    @Test func aGroupedFormReportsItsContentHeight() async throws {
        let probe = HeightProbe()
        let view = Form {
            ForEach(0..<40, id: \.self) { index in
                Section { Text(verbatim: "Row \(index)") }
            }
        }
        .formStyle(.grouped)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in
            probe.height = height
        }
        .frame(width: 460, height: 300)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        for _ in 0..<20 where probe.height == 0 {
            try await Task.sleep(for: .milliseconds(50))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        window.close()

        #expect(probe.height > 300)
    }
}

@MainActor
private final class HeightProbe {
    var height: CGFloat = 0
}

import AppKit
import SwiftUI

/// Fits the Settings window **once each time it opens**: `openingWidth` wide, as tall as the form, up
/// to 70% of the screen's visible height (user request 2026-12-07: "66 to 75 percent … if content
/// requires it"); beyond that the form scrolls. After that the size is the user's.
///
/// Why not let the window follow its content: that is what crashed on 2026-12-07 — a window
/// resized from SwiftUI content inside a layout pass asks for another pass, and AppKit aborts
/// (`_postWindowNeedsUpdateConstraints`). Here the frame is set explicitly, on the next run-loop
/// turn — never inside a layout pass — and at most once per opening, so nothing can loop.
struct SettingsWindowFitter: NSViewRepresentable {
    /// The form's scroll content height plus its insets; 0 until the first layout measured it.
    let contentHeight: CGFloat

    static let minimumHeight: CGFloat = 420
    /// The width each opening starts at (user request 2026-12-07: "20% less wide" than the ~780
    /// the window had grown to). Set here too, because SwiftUI restores a remembered frame.
    static let openingWidth: CGFloat = 620
    static let screenShare: CGFloat = 0.7

    func makeNSView(context: Context) -> NSView { InitialFocusView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.fitIfNeeded(window: nsView.window, contentHeight: contentHeight)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The height the window's content area gets: the content's, clamped to
    /// `minimumHeight…screenShare × visible`. Pure, so it is testable.
    static func targetHeight(content: CGFloat, visibleScreenHeight: CGFloat) -> CGFloat {
        let cap = max(minimumHeight, (visibleScreenHeight * screenShare).rounded())
        return min(max(content.rounded(.up), minimumHeight), cap)
    }

    @MainActor
    final class Coordinator {
        /// The window already fitted during this opening; cleared when it closes.
        private weak var fittedWindow: NSWindow?
        private var closeObserver: (any NSObjectProtocol)?

        deinit {
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        }

        func fitIfNeeded(window: NSWindow?, contentHeight: CGFloat) {
            guard let window, contentHeight > 0, fittedWindow !== window else { return }
            fittedWindow = window
            observeClose(of: window)

            // Next turn: whatever layout pass delivered the measurement has finished by then.
            DispatchQueue.main.async { [weak window] in
                guard let window, let screen = window.screen ?? NSScreen.main else { return }
                let target = SettingsWindowFitter.targetHeight(
                    content: contentHeight,
                    visibleScreenHeight: screen.visibleFrame.height
                )
                let current = window.contentRect(forFrameRect: window.frame)
                guard abs(current.height - target) >= 1
                        || abs(current.width - SettingsWindowFitter.openingWidth) >= 1 else { return }

                // Keep the title bar where it is: grow or shrink downwards, then stay on screen.
                var content = current
                content.size.width = SettingsWindowFitter.openingWidth
                content.size.height = target
                content.origin.y = current.maxY - target
                var frame = window.frameRect(forContentRect: content)
                frame.origin.y = max(frame.origin.y, screen.visibleFrame.minY)
                window.setFrame(frame, display: true, animate: false)
            }
        }

        /// The next opening fits again: the content may have changed while it was closed.
        private func observeClose(of window: NSWindow) {
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    if let window { SettingsWindowFitter.returnToTop(window) }
                    self?.fittedWindow = nil
                }
            }
        }
    }

    /// SwiftUI keeps the closed window with its scroll position and focus, so both are reset for
    /// the next opening. AppKit, not SwiftUI state: a state change here would fit a closing window.
    static func returnToTop(_ window: NSWindow) {
        window.makeFirstResponder(window.initialFirstResponder)
        guard let content = window.contentView, let scrollView = firstScrollView(in: content) else { return }
        let clip = scrollView.contentView
        let documentHeight = scrollView.documentView?.frame.height ?? 0
        let top = clip.isFlipped
            ? -clip.contentInsets.top
            : documentHeight - clip.bounds.height + clip.contentInsets.top
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
        scrollView.reflectScrolledClipView(clip)
    }

    static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for subview in view.subviews {
            if let found = firstScrollView(in: subview) { return found }
        }
        return nil
    }

    /// Takes the focus when the window opens (user report 2026-12-23: "settings starts scrolled to
    /// bottom"). Otherwise macOS gives it to the first text field, the Service ports near the end
    /// of the form, and scrolls down to show it.
    final class InitialFocusView: NSView {
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.initialFirstResponder = self
        }
    }
}

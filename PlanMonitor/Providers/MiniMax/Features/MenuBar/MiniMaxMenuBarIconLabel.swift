import AppKit
import SwiftUI

/// MiniMax's menu-bar label:
///   icon → the tightest window of any pool, coloured by severity; an exhausted window is critical
///   text → the window the user picked, in the global remaining/used sense, tinted by its used share
///
/// The glyph is `millsign.ring.dashed` (₥, for MiniMax), unmistakable beside the other providers'
/// `₵ $ € ₲ ₧ ₳` — not a statement about currency.
enum MiniMaxMenuBarLabel {
    static let symbolName = "millsign.ring.dashed"

    static func make(
        snapshot: MiniMaxSnapshot,
        connectionState: MiniMaxConnectionState,
        display: MiniMaxMenuBarDisplay,
        showRemainingPercent: Bool,
        ringFill: Double?,
        font: NSFont
    ) -> MenuBarLabel {
        // Connected only: a refused key shows no figures anywhere, the bar included.
        var connected = false
        if case .connected = connectionState { connected = true }
        let digits = connected
            ? MiniMaxMenuBarDigits.resolve(display: display, usage: snapshot.usage, showRemainingPercent: showRemainingPercent)
            : MiniMaxMenuBarDigits.Resolved(text: nil, severityFraction: nil)
        let used: Double? = connected ? snapshot.usage?.worstUsedFraction : nil

        return MenuBarLabel(
            symbolName: symbolName,
            fallbackSymbol: "ring.dashed",
            // From the view model's `ringSource`; `nil` leaves the ring whole.
            variableValue: ringFill,
            symbolTint: MiniMaxSeverity(used).iconTint,
            text: digits.text,
            textTint: digits.text == nil ? nil : MiniMaxSeverity(digits.severityFraction).tint,
            font: font,
            accessibilityLabel: String(localized: "PlanMonitor for MiniMax"),
            accessibilityValue: digits.text ?? String(localized: "Not connected")
        )
    }
}

/// The text the MiniMax menu-bar item shows, and the used fraction that should tint it. Percentages
/// are truncated and written `61%`, as `MenuBarUsageDigits` writes them.
nonisolated enum MiniMaxMenuBarDigits {
    struct Resolved: Equatable, Sendable {
        var text: String?
        /// The *used* share of what is on show, whatever sense the digits read in.
        var severityFraction: Double?
    }

    /// The primary pool's chosen window, else its other one; no usage draws nothing — never `0%`.
    static func resolve(display: MiniMaxMenuBarDisplay, usage: MiniMaxUsage?, showRemainingPercent: Bool) -> Resolved {
        guard let window = usage?.window(preferring: display.kind) else {
            return Resolved(text: nil, severityFraction: nil)
        }
        let percent = window.effectivePercent
        return Resolved(
            text: "\(Int(showRemainingPercent ? max(0, 100 - percent) : percent))%",
            severityFraction: percent / 100
        )
    }
}

/// `OpenCodeSeverity`, copied and renamed rather than shared: one module is one namespace.
/// Thresholds on a *used* fraction.
nonisolated enum MiniMaxSeverity: Equatable, Sendable {
    case normal
    case warning
    case critical

    init(_ usedFraction: Double?) {
        guard let usedFraction else { self = .normal; return }
        switch usedFraction {
        case ..<0.65: self = .normal
        case 0.65..<0.90: self = .warning
        default: self = .critical
        }
    }

    /// For the digits: nil means "no tint" — the adaptive grey, correct for normal.
    var tint: NSColor? {
        switch self {
        case .normal: nil
        case .warning: Self.warningColor
        case .critical: .systemRed
        }
    }

    /// For the menu-bar glyph: always coloured, matching the gauge in the dropdown.
    var iconTint: NSColor {
        switch self {
        case .normal: .systemGreen
        case .warning: Self.warningColor
        case .critical: .systemRed
        }
    }

    nonisolated static let warningColor = NSColor(srgbRed: 0.82, green: 0.42, blue: 0.04, alpha: 1)

    var color: Color {
        switch self {
        case .normal: .green
        case .warning: Color(red: 0.82, green: 0.42, blue: 0.04)
        case .critical: .red
        }
    }
}

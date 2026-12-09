import AppKit
import SwiftUI

/// Alibaba's menu-bar label:
///   icon → the most-used window, coloured by severity
///   text → the same window's percentage, in the global remaining/used sense
/// The glyph is `chineseyuanrenminbisign.ring.dashed` (¥ in the dashed ring), in the family of the
/// other providers' currency-sign rings — not a statement about currency.
enum AlibabaMenuBarLabel {
    static let symbolName = "chineseyuanrenminbisign.ring.dashed"

    static func make(
        usage: AlibabaUsage,
        showsUsage: Bool,
        showRemainingPercent: Bool,
        font: NSFont
    ) -> MenuBarLabel {
        let digits = showsUsage
            ? AlibabaMenuBarDigits.resolve(usage: usage, showRemainingPercent: showRemainingPercent)
            : AlibabaMenuBarDigits.Resolved(text: nil, severityFraction: nil)
        let worst = showsUsage ? usage.worstUsedFraction : nil

        return MenuBarLabel(
            symbolName: symbolName,
            fallbackSymbol: "ring.dashed",
            variableValue: nil,
            symbolTint: AlibabaSeverity(worst).iconTint,
            text: digits.text,
            textTint: digits.text == nil ? nil : AlibabaSeverity(digits.severityFraction).tint,
            font: font,
            accessibilityLabel: String(localized: "PlanMonitor for Alibaba"),
            accessibilityValue: digits.text ?? String(localized: "Not set up")
        )
    }
}

/// The text the Alibaba menu-bar item shows, and the used fraction that should tint it: the
/// most-used window, truncated and written `45%`. No window draws nothing — never `0%`.
nonisolated enum AlibabaMenuBarDigits {
    struct Resolved: Equatable, Sendable {
        var text: String?
        /// The *used* share on show, whatever sense the digits read in. `nil` when nothing is shown.
        var severityFraction: Double?
    }

    static func resolve(usage: AlibabaUsage, showRemainingPercent: Bool) -> Resolved {
        guard let window = usage.menuBarWindow else { return Resolved(text: nil, severityFraction: nil) }
        let usedPercent = window.effectivePercent
        let shown = showRemainingPercent ? max(0, 100 - usedPercent) : usedPercent
        return Resolved(text: "\(Int(shown + 1e-9))%", severityFraction: usedPercent / 100)
    }
}

/// `OpenCodeSeverity`, copied and renamed rather than shared: one module is one namespace.
/// Thresholds on a *used* fraction.
nonisolated enum AlibabaSeverity: Equatable, Sendable {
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

    var tint: NSColor? {
        switch self {
        case .normal: nil
        case .warning: Self.warningColor
        case .critical: .systemRed
        }
    }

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

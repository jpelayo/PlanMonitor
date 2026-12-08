import Foundation

/// The text the OpenCode menu-bar item shows, and the used fraction that should tint it.
///
/// Plain numbers in, text out, no colour decided here. Percentages are truncated and written
/// `61%`, as `MenuBarUsageDigits` writes them for Claude, Codex and Grok; the balance is whole
/// units, truncated, in the user's `CurrencyStyle`.
nonisolated enum OpenCodeMenuBarDigits {
    struct Resolved: Equatable, Sendable {
        var text: String?
        /// The *used* share of what is on show, whatever sense the digits read in, so tint means
        /// one thing everywhere: a Go window's used share, or 1 for a balance at zero. `nil` when
        /// nothing is on show or nothing warrants a tint.
        var severityFraction: Double?
    }

    /// - The balance choice: what can still be spent; no balance draws nothing, never `0$`.
    /// - A Go choice: the window asked for, else the nearest one reported, so a choice never blanks
    ///   while any Go window exists. While that window is full (rate-limited, or at 100%) and there
    ///   is balance left to spend, the balance instead (user decision, 2026-10-22). No Go draws
    ///   nothing — never `0%`.
    static func resolve(
        display: OpenCodeMenuBarDisplay,
        go: OpenCodeGoUsage?,
        balance: OpenCodeBalance?,
        showRemainingPercent: Bool,
        style: CurrencyStyle
    ) -> Resolved {
        guard let kind = display.goKind else {
            return balance.map { money($0, style: style) } ?? .nothing
        }
        guard let window = go?.window(preferring: kind) else { return .nothing }
        if window.isRateLimited, let balance, !balance.isExhausted {
            return money(balance, style: style)
        }
        let percent = window.effectivePercent
        return Resolved(
            text: "\(Int(showRemainingPercent ? max(0, 100 - percent) : percent))%",
            severityFraction: percent / 100
        )
    }

    private static func money(_ balance: OpenCodeBalance, style: CurrencyStyle) -> Resolved {
        Resolved(
            text: OpenCodeMoney.formatMenuBar(max(0, balance.spendable), style: style),
            severityFraction: balance.isExhausted ? 1 : nil
        )
    }
}

private extension OpenCodeMenuBarDigits.Resolved {
    // `nonisolated`: an extension's members default to the main actor in this target, and the
    // resolver that reads this is not on it.
    nonisolated static let nothing = Self(text: nil, severityFraction: nil)
}

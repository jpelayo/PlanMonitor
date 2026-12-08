import Foundation

/// What the OpenCode menu-bar item shows: one Go window's percentage, in the sense the global
/// "Show percentage" picks, as Claude, Codex and Grok do (user decision, 2026-10-22), or the credit
/// balance (added 2026-12-07, when a personal key proved able to read it).
///
/// A Go choice switches to the balance while its window is full, as long as there is some balance
/// to spend (user decision, 2026-10-22) — see `OpenCodeMenuBarDigits.resolve`.
nonisolated enum OpenCodeMenuBarDisplay: String, CaseIterable, Sendable {
    case goRolling
    case goWeekly
    case goMonthly
    case balance

    /// The 5-hour window, the one Go rate-limits on first.
    static let `default` = OpenCodeMenuBarDisplay.goRolling

    var displayName: String {
        switch self {
        case .goRolling: String(localized: "Go 5-hour limit")
        case .goWeekly: String(localized: "Go weekly limit")
        case .goMonthly: String(localized: "Go monthly limit")
        case .balance: String(localized: "Credit balance")
        }
    }

    /// The Go window this choice reads; `nil` for the balance.
    var goKind: OpenCodeGoUsage.Kind? {
        switch self {
        case .goRolling: .rolling
        case .goWeekly: .weekly
        case .goMonthly: .monthly
        case .balance: nil
        }
    }
}

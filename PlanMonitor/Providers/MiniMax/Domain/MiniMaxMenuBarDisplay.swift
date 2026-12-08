import Foundation

/// Which Token Plan window the MiniMax menu-bar item shows, in the sense the global "Show
/// percentage" picks. Persisted under `minimax.menuBarDisplay`.
nonisolated enum MiniMaxMenuBarDisplay: String, CaseIterable, Sendable {
    case fiveHour
    case weekly

    /// The 5-hour window, the one that stops requests first.
    static let `default` = MiniMaxMenuBarDisplay.fiveHour

    var displayName: String {
        switch self {
        case .fiveHour: String(localized: "5-hour limit")
        case .weekly: String(localized: "Weekly limit")
        }
    }

    var kind: MiniMaxUsage.Kind {
        switch self {
        case .fiveHour: .fiveHour
        case .weekly: .weekly
        }
    }
}

/// What fills the ring around MiniMax's menu-bar glyph: what is **left** of a window, as the other
/// providers' rings. Persisted under `minimax.ringSource`.
nonisolated enum MiniMaxRingSource: String, CaseIterable, Sendable {
    /// The whole ring, as the other providers' "Disabled".
    case off
    case fiveHour
    case weekly

    var displayName: String {
        switch self {
        case .off: String(localized: "Disabled")
        case .fiveHour: String(localized: "5-hour limit")
        case .weekly: String(localized: "Weekly limit")
        }
    }

    var caption: String? {
        switch self {
        case .off: nil
        case .fiveHour, .weekly: String(localized: "A full ring is an unused window.")
        }
    }

    /// The fill for `MenuBarLabel.variableValue`, quantised to the ring's dashes. `nil` leaves the
    /// ring whole, as `off` does.
    func fill(for snapshot: MiniMaxSnapshot) -> Double? {
        let kind: MiniMaxUsage.Kind
        switch self {
        case .off: return nil
        case .fiveHour: kind = .fiveHour
        case .weekly: kind = .weekly
        }
        guard let window = snapshot.usage?.window(preferring: kind) else { return nil }
        return MenuBarUsageRing.quantise(min(max(1 - window.effectivePercent / 100, 0), 1))
    }
}

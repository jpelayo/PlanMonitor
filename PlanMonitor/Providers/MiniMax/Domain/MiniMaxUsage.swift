import Foundation

/// One Token Plan window, as `GET /v1/token_plan/remains` reports it: a used percentage and the
/// moment it resets.
nonisolated struct MiniMaxWindow: Codable, Equatable, Sendable {
    /// 0–100.
    var usedPercent: Double
    var resetsAt: Date?
    /// The backend's status said the window is used up (`2`): requests stop until the reset.
    var isExhausted: Bool

    init(usedPercent: Double, resetsAt: Date?, isExhausted: Bool = false) {
        let clamped = min(max(usedPercent, 0), 100)
        self.usedPercent = clamped
        self.resetsAt = resetsAt
        self.isExhausted = isExhausted || clamped >= 100
    }

    /// What the menu bar and the severity read: an exhausted window is a full one.
    var effectivePercent: Double {
        isExhausted ? 100 : usedPercent
    }
}

/// One model pool of the plan. Today the API reports a single one, `general`; non-video models
/// need room in both windows, video models only in the weekly one (MiniMax FAQ).
nonisolated struct MiniMaxModelUsage: Codable, Equatable, Sendable, Identifiable {
    var name: String
    var fiveHour: MiniMaxWindow?
    var weekly: MiniMaxWindow?

    var id: String { name }

    var windows: [MiniMaxWindow] { [fiveHour, weekly].compactMap { $0 } }
}

/// The plan's pools. Never empty: a reply without any readable window is not usage.
nonisolated struct MiniMaxUsage: Codable, Equatable, Sendable {
    nonisolated enum Kind: String, CaseIterable, Sendable {
        case fiveHour
        case weekly
    }

    var models: [MiniMaxModelUsage]

    static let fiveHourDuration: TimeInterval = 5 * 3600
    static let weeklyDuration: TimeInterval = 7 * 24 * 3600
    static let generalModel = "general"

    /// The pool the menu bar reads: `general`, else the first reported.
    var primary: MiniMaxModelUsage? {
        models.first { $0.name == Self.generalModel } ?? models.first
    }

    var isExhausted: Bool { models.contains { $0.windows.contains(where: \.isExhausted) } }

    /// The tightest window of any pool, as a used fraction for the severity enum.
    var worstUsedFraction: Double? {
        models.flatMap(\.windows).map(\.effectivePercent).max().map { $0 / 100 }
    }

    /// The primary pool's window asked for, else its other one — a choice never blanks while
    /// either window exists.
    func window(preferring kind: Kind) -> MiniMaxWindow? {
        guard let primary else { return nil }
        switch kind {
        case .fiveHour: return primary.fiveHour ?? primary.weekly
        case .weekly: return primary.weekly ?? primary.fiveHour
        }
    }
}

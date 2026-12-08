import Foundation

/// Everything the MiniMax dropdown and menu-bar label draw, from one poll. `nil` means "not
/// reported", never zero.
nonisolated struct MiniMaxSnapshot: Codable, Equatable, Sendable {
    var usage: MiniMaxUsage?
    var fetchedAt: Date?

    static let empty = MiniMaxSnapshot(usage: nil, fetchedAt: nil)

    var isEmpty: Bool { usage == nil }
}

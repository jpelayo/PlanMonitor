import Foundation

/// Everything the OpenCode dropdown and menu-bar label draw, from one poll of two endpoints:
///
/// - **Go** — the subscription's 5-hour, weekly and monthly windows, from the inference backend.
/// - **Credit balance** — the workspace's Console credit, from `billing/status`, readable only with
///   a personal key of an owner or admin.
///
/// This month's spend against a budget was removed on 2026-12-07 (user decision): its endpoint
/// answers 403 to every key since budgets became Controls policies.
///
/// Every figure is optional, and `nil` means "not reported", never zero.
nonisolated struct OpenCodeSnapshot: Codable, Equatable, Sendable {
    /// The Go subscription's windows. `nil` when the workspace has no Go subscription or the key
    /// cannot read it.
    var go: OpenCodeGoUsage?
    /// `nil` when the key cannot read billing.
    var balance: OpenCodeBalance?
    var fetchedAt: Date?

    static let empty = OpenCodeSnapshot(go: nil, balance: nil, fetchedAt: nil)

    var isEmpty: Bool { go == nil && balance == nil }

    /// The next snapshot from one poll. A half that failed transiently keeps the previous figures —
    /// stale beats nothing — while a half the key cannot read is cleared.
    static func merging(
        previous: OpenCodeSnapshot,
        balance: OpenCodePollHalf<OpenCodeBalance>,
        go: OpenCodePollHalf<OpenCodeGoUsage>,
        fetchedAt: Date
    ) -> OpenCodeSnapshot {
        var next = previous
        switch balance {
        case .read(let value): next.balance = value
        case .unreadable: next.balance = nil
        case .unchanged: break
        }
        switch go {
        case .read(let usage): next.go = usage
        case .unreadable: next.go = nil
        case .unchanged: break
        }
        next.fetchedAt = fetchedAt
        return next
    }
}

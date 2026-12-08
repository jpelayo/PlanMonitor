import Foundation

/// The workspace's Console credit, in dollars, as `billing/status` reports it.
nonisolated struct OpenCodeBalance: Codable, Equatable, Sendable {
    /// The prepaid balance.
    var balance: Decimal
    /// What can still be spent, a credit limit included. `nil` when not reported.
    var available: Decimal?
    /// Set only when usage draws on a credit limit instead of a prepaid balance.
    var creditLimit: Decimal?
    /// `prepaid`, … — kept verbatim, never interpreted.
    var billingMode: String?

    /// The figure the menu bar and the Balances row show: what can still be spent.
    var spendable: Decimal { available ?? balance }

    /// Paid requests fail with HTTP 402 at zero (docs, Billing).
    var isExhausted: Bool { spendable <= 0 }
}

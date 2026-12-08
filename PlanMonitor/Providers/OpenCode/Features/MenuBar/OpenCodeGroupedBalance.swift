import Foundation

/// OpenCode in the grouped dropdown's Balances block: one row with the credit that can still be
/// spent, written with OpenCode's own currency style exactly as its dropdown writes it. Only when
/// connected and the key reads the balance — the Connect and Replace key buttons already live in
/// OpenCode's own section, so they are not repeated here.
enum OpenCodeGroupedBalance {
    static func lines(
        snapshot: OpenCodeSnapshot,
        connectionState: OpenCodeConnectionState,
        style: CurrencyStyle
    ) -> [BalanceLine] {
        guard case .connected = connectionState, let balance = snapshot.balance else { return [] }
        return [
            BalanceLine(
                id: "opencode.credit",
                provider: ProviderID.opencode.displayName,
                kind: String(localized: "Credit"),
                amount: OpenCodeMoney.format(balance.spendable, style: style),
                critical: balance.isExhausted
            )
        ]
    }
}

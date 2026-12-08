import Foundation

/// OpenRouter for the Service: money only (pay-as-you-go, ranked under `paid`). Key budgets go out
/// by **position** only — their names and labels are free text the user typed, and their hashes
/// identify keys — and disabled keys are left out, as the dropdown leaves them out by default.
extension OpenRouterBudgetViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        let state: ServiceState
        switch connectionState {
        case .connected: state = .connected
        case .validating: state = .connecting
        case .disconnected: state = .signedOut
        case .invalidKey: state = .invalidKey
        }
        guard state == .connected else { return ServiceProviderReport(id: id, state: state) }

        let usd = "USD"
        var money: [ServiceMoney] = []
        if let credit = snapshot.accountCredit {
            money.append(ServiceMoney(
                id: "credit", left: credit.remaining, used: credit.totalUsed, limit: credit.totalPurchased, currency: usd
            ))
        }
        for (index, budget) in snapshot.keyBudgets.filter({ !$0.disabled }).enumerated() {
            money.append(ServiceMoney(
                id: "key\(index + 1)",
                left: budget.remaining,
                used: budget.spent,
                limit: budget.limit,
                currency: usd,
                resetsAt: budget.window.nextReset
            ))
        }
        if let spent = snapshot.spentToday {
            money.append(ServiceMoney(id: "today", used: spent, currency: usd))
        }
        if let spent = snapshot.spentThisMonth {
            money.append(ServiceMoney(id: "month", used: spent, currency: usd))
        }

        return ServiceProviderReport(
            id: id,
            state: .connected,
            updated: lastUpdated,
            stale: ServiceExportSupport.isStale(lastUpdated: lastUpdated, pollingIntervalMinutes: pollingIntervalMinutes, isDemo: isDemoMode),
            error: ServiceExportSupport.errorCode(errorMessage),
            money: money,
            paid: true,
            sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
        )
    }
}

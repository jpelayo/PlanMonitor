import Foundation

/// OpenCode for the Service: the three Go windows, each with the white marker the dropdown draws
/// (rolling 5 h, weekly, monthly anchored to the subscription), and the credit balance. A limited
/// window reads full, as everywhere else. The key prefix (`identityLabel`) is never exported.
/// `sub_based` (`ProviderID.billing`): the credit goes out as the plan's money, never as payg.
extension OpenCodeViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        let state: ServiceState
        switch connectionState {
        case .connected: state = .connected
        case .validating: state = .connecting
        case .disconnected: state = .signedOut
        case .invalidKey: state = .invalidKey
        }
        guard state == .connected else { return ServiceProviderReport(id: id, state: state) }

        var windows: [ServiceWindow] = []
        if let go = snapshot.go {
            if let rolling = go.rolling {
                windows.append(ServiceWindow(
                    id: "5h", used: rolling.effectivePercent, resetsAt: rolling.resetsAt,
                    duration: OpenCodeGoUsage.rollingDuration, marker: true
                ))
            }
            if let weekly = go.weekly {
                windows.append(ServiceWindow(
                    id: "7d", used: weekly.effectivePercent, resetsAt: weekly.resetsAt,
                    duration: ServiceExportSupport.sevenDays, marker: true
                ))
            }
            if let monthly = go.monthly {
                windows.append(ServiceWindow(
                    id: "month", used: monthly.effectivePercent, resetsAt: monthly.resetsAt,
                    duration: OpenCodeGoUsage.monthlyDuration(endingAt: monthly.resetsAt), marker: true
                ))
            }
        }

        var money: [ServiceMoney] = []
        if let balance = snapshot.balance {
            money.append(ServiceMoney(id: "credit", left: balance.spendable, limit: balance.creditLimit, currency: "USD"))
        }

        let status: ServiceStatus
        switch displayedSystemStatus {
        case .operational: status = .operational
        case .degraded: status = .degraded
        case .outage: status = .outage
        }
        return ServiceProviderReport(
            id: id,
            state: .connected,
            updated: lastUpdated,
            stale: isStale,
            status: statusFetchedAt == nil ? nil : status,
            error: ServiceExportSupport.errorCode(errorMessage),
            windows: windows,
            // sub_based even when only the credit balance is readable: its nature is the Go plan.
            money: money,
            sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
        )
    }
}

import Foundation

/// OpenCode for the Service, under two ids (user rule, 2026-12-10):
/// - `opencodego` — the Go subscription's three windows, each with the white marker the dropdown
///   draws (rolling 5 h, weekly, monthly anchored to the subscription), and the session time, which
///   is tracked from those percentages.
/// - `opencode` — the credit balance, which OpenCode Go and OpenCode Zen share.
///
/// Both carry the same state, freshness, status and error: one key, one poll, one status page. A
/// limited window reads full, as everywhere else. The key prefix (`identityLabel`) is never
/// exported. Both are `sub_based` (`ProviderID.billing`): the credit goes out as the plan's money,
/// never as payg.
extension OpenCodeViewModel {
    func serviceReports() -> [ServiceProviderReport] {
        let goID = ProviderID.openCodeGoServiceID
        let creditID = ProviderID.opencode.rawValue

        let state: ServiceState
        switch connectionState {
        case .connected: state = .connected
        case .validating: state = .connecting
        case .disconnected: state = .signedOut
        case .invalidKey: state = .invalidKey
        }
        guard state == .connected else {
            return [ServiceProviderReport(id: goID, state: state), ServiceProviderReport(id: creditID, state: state)]
        }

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
        let shownStatus = statusFetchedAt == nil ? nil : status
        let error = ServiceExportSupport.errorCode(errorMessage)
        return [
            ServiceProviderReport(
                id: goID,
                state: .connected,
                updated: lastUpdated,
                stale: isStale,
                status: shownStatus,
                error: error,
                windows: windows,
                sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
            ),
            ServiceProviderReport(
                id: creditID,
                state: .connected,
                updated: lastUpdated,
                stale: isStale,
                status: shownStatus,
                error: error,
                // sub_based: the credit is the plan's own money, never payg.
                money: money
            ),
        ]
    }
}

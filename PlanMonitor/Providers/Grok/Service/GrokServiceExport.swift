import Foundation

/// Grok for the Service: the shared weekly pool (or, without one, the monthly allowance), exactly
/// as the dropdown chooses between them, plus the dollar credits. Grok's own model — one weekly
/// pool shared by every product — is kept; nothing here is reinterpreted with another provider's.
/// The account identity and the pending sign-in code are never read.
extension GrokUsageViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        let state: ServiceState
        switch authState {
        case .authenticated: state = .connected
        case .restoring, .refreshing: state = .connecting
        case .unauthenticated, .reimportRequired: state = .signedOut
        case .failed: state = .error
        }
        guard state == .connected else { return ServiceProviderReport(id: id, state: state) }

        let usage = usageData
        var windows: [ServiceWindow] = []
        if let used = usage.usedPercent {
            windows.append(ServiceWindow(
                id: "7d", used: used, resetsAt: usage.weeklyResetsAt,
                duration: ServiceExportSupport.sevenDays, marker: true
            ))
        } else if let limit = usage.monthlyLimit, let used = usage.monthlyUsed, limit > 0 {
            windows.append(ServiceWindow(
                id: "month", used: min(used / limit * 100, 100), resetsAt: usage.monthlyResetsAt,
                duration: nil, marker: false
            ))
        }

        var money: [ServiceMoney] = []
        if let balance = usage.prepaidBalance {
            money.append(ServiceMoney(id: "credits", left: Decimal(balance), currency: "USD"))
        }
        if let cap = usage.onDemandCap, cap > 0 {
            let used = usage.onDemandUsed ?? 0
            money.append(ServiceMoney(
                id: "onDemand", left: Decimal(max(0, cap - used)), used: Decimal(used), limit: Decimal(cap), currency: "USD"
            ))
        }

        let status: ServiceStatus? = visibleGrokSystemStatus.map {
            switch $0 {
            case .operational: .operational
            case .degraded: .degraded
            case .outage: .outage
            }
        }
        return ServiceProviderReport(
            id: id,
            state: .connected,
            updated: lastUpdated,
            stale: ServiceExportSupport.isStale(lastUpdated: lastUpdated, pollingIntervalMinutes: pollingIntervalMinutes, isDemo: isDemoMode),
            status: status,
            error: ServiceExportSupport.errorCode(errorMessage),
            windows: windows,
            money: money,
            sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
        )
    }
}

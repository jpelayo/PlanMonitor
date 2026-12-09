import Foundation

/// Codex for the Service. The slots keep the meaning `CodexUsagePollingService.mapLimitsToSlots`
/// gave them — `sevenDayOpus*` is a model-scoped **5-hour** window, `sevenDaySonnet*` a weekly one —
/// so the ids say what they are, never the inherited field names. Labels are the backend's own
/// model names. The account email (in `authState`) is never read.
extension CodexUsageViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        var state: ServiceState
        switch authState {
        case .authenticated: state = .connected
        case .unauthenticated: state = .signedOut
        case .unknown, .authenticating, .restoring: state = .connecting
        }
        // The terminal route feeds the same figures without a web session (2026-12-09).
        if state != .connected, terminalConnected { state = .connected }
        guard state == .connected else { return ServiceProviderReport(id: id, state: state) }

        let usage = usageData
        let five = ServiceExportSupport.fiveHours
        let week = ServiceExportSupport.sevenDays
        var windows: [ServiceWindow] = []
        if let used = usage.fiveHourUtilization {
            windows.append(ServiceWindow(id: "5h", used: used, resetsAt: usage.fiveHourResetsAt, duration: five, marker: false))
        }
        if let used = usage.sevenDayUtilization {
            windows.append(ServiceWindow(id: "7d", used: used, resetsAt: usage.sevenDayResetsAt, duration: week, marker: true))
        }
        if let used = usage.sevenDayOpusUtilization {
            windows.append(ServiceWindow(id: "model_5h", label: usage.sevenDayOpusName, used: used, resetsAt: usage.sevenDayOpusResetsAt, duration: five, marker: false))
        }
        if let used = usage.sevenDaySonnetUtilization {
            windows.append(ServiceWindow(id: "model_7d", label: usage.sevenDaySonnetName, used: used, resetsAt: usage.sevenDaySonnetResetsAt, duration: week, marker: true))
        }
        if let used = usage.extraUsageUtilization {
            windows.append(ServiceWindow(id: "review", label: usage.extraUsageName, used: used, resetsAt: usage.extraUsageResetsAt, duration: nil, marker: false))
        }

        var money: [ServiceMoney] = []
        if usage.overageEnabled == true, let limit = usage.overageMonthlyLimit {
            let used = usage.overageUsedCredits ?? 0
            money.append(ServiceMoney(
                id: "overage",
                left: .fromMinorUnits(max(0, limit - used)),
                used: .fromMinorUnits(used),
                limit: .fromMinorUnits(limit),
                currency: usage.overageCurrency
            ))
        }
        if let remaining = usage.prepaidCreditsRemaining {
            money.append(ServiceMoney(
                id: "prepaid",
                left: .fromMinorUnits(remaining),
                limit: .fromMinorUnits(usage.prepaidCreditsTotal),
                currency: usage.prepaidCreditsCurrency
            ))
        }

        let status: ServiceStatus? = visibleCodexSystemStatus.map {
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
            plan: usage.planTier.rawValue,
            windows: windows,
            money: money,
            sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
        )
    }
}

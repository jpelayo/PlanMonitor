import Foundation

/// Claude for the Service: exactly the windows and money the dropdown draws, as plain values.
/// The account email (in `authState`) is never read.
extension ClaudeUsageViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        let state: ServiceState
        switch authState {
        case .authenticated: state = .connected
        case .unauthenticated: state = .signedOut
        case .unknown, .authenticating, .restoring: state = .connecting
        }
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
            windows.append(ServiceWindow(id: "7d_opus", used: used, resetsAt: usage.sevenDayOpusResetsAt, duration: week, marker: true))
        }
        if let label = usage.sevenDayScopedLabel, let used = usage.sevenDayScopedUtilization {
            windows.append(ServiceWindow(id: "7d_scoped", label: label, used: used, resetsAt: usage.sevenDayScopedResetsAt, duration: week, marker: true))
        }
        if let used = usage.sevenDaySonnetUtilization {
            windows.append(ServiceWindow(id: "7d_sonnet", used: used, resetsAt: usage.sevenDaySonnetResetsAt, duration: week, marker: true))
        }
        if let used = usage.extraUsageUtilization, !usage.hasExtraUsageAccounting {
            windows.append(ServiceWindow(id: "extra", used: used, resetsAt: usage.extraUsageResetsAt, duration: nil, marker: false))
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
        if usage.hasAvailablePrepaidCredits {
            money.append(ServiceMoney(
                id: usage.prepaidCreditsArePromotional == true ? "promo" : "prepaid",
                left: .fromMinorUnits(usage.prepaidCreditsRemaining),
                limit: .fromMinorUnits(usage.prepaidCreditsTotal),
                currency: usage.prepaidCreditsCurrency
            ))
        }
        if usage.hasAvailablePaidCredits {
            money.append(ServiceMoney(
                id: "credits",
                left: .fromMinorUnits(usage.paidCreditsRemaining),
                limit: .fromMinorUnits(usage.paidCreditsTotal),
                currency: usage.paidCreditsCurrency
            ))
        }
        if let invoice = usage.pendingInvoiceAmount {
            money.append(ServiceMoney(id: "invoice", used: .fromMinorUnits(invoice), currency: usage.overageCurrency))
        }

        let status: ServiceStatus? = visibleClaudeSystemStatus.map {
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

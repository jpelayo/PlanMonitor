import Foundation

/// Claude-API (the console org) for the Service: money only, ranked under `paid`. Its figures are
/// the console org's, never Claude's subscription figures. The organization name is **not**
/// exported — console orgs are often named after the account's email — nor the promo tranche name.
extension ClaudePlatformViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        let state: ServiceState
        switch authState {
        case .authenticated: state = .connected
        case .unauthenticated: state = .signedOut
        case .unknown, .authenticating, .restoring: state = .connecting
        }
        guard state == .connected else { return ServiceProviderReport(id: id, state: state) }

        let figures = snapshot
        let exponent = figures.exponent
        func amount(_ minor: Int?) -> Decimal? { .fromMinorUnits(minor, exponent: exponent) }

        var money: [ServiceMoney] = []
        if let prepaid = figures.prepaidRemaining {
            money.append(ServiceMoney(id: "credit", left: amount(prepaid), currency: figures.currency))
        }
        if let remaining = figures.promoRemaining {
            money.append(ServiceMoney(
                id: "promo", left: amount(remaining), limit: amount(figures.promoGranted),
                currency: figures.currency, resetsAt: figures.promoExpiresAt
            ))
        }
        if let used = figures.spendUsed {
            let ceiling = figures.spendCeiling
            money.append(ServiceMoney(
                id: "spend",
                left: ceiling.map { amount(max(0, $0 - used)) } ?? nil,
                used: amount(used),
                limit: amount(ceiling),
                currency: figures.currency,
                resetsAt: figures.spendResetsAt
            ))
        }
        if let invoice = figures.pendingInvoice {
            money.append(ServiceMoney(id: "invoice", used: amount(invoice), currency: figures.currency))
        }

        let status: ServiceStatus? = visibleSystemStatus.map {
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
            stale: isStale,
            status: status,
            error: ServiceExportSupport.errorCode(errorMessage),
            money: money,
            paid: true,
            sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
        )
    }
}

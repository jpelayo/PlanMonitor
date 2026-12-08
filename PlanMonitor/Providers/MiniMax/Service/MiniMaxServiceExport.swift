import Foundation

/// MiniMax for the Service: each pool's 5-hour and weekly windows, both with the white marker the
/// dropdown draws. A single pool exports `5h` / `7d`; with several, the primary keeps those ids and
/// the others get `<pool>_5h` / `<pool>_7d` with the pool name (from the API) as label. No money,
/// no plan: a key reads neither. The key prefix (`identityLabel`) is never exported.
extension MiniMaxViewModel {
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
        if let usage = snapshot.usage {
            let primary = usage.primary?.name
            for model in usage.models {
                let isPrimary = model.name == primary
                let prefix = isPrimary ? "" : "\(model.name)_"
                let label = isPrimary ? nil : model.name
                if let window = model.fiveHour {
                    windows.append(ServiceWindow(
                        id: prefix + "5h", label: label, used: window.effectivePercent, resetsAt: window.resetsAt,
                        duration: MiniMaxUsage.fiveHourDuration, marker: true
                    ))
                }
                if let window = model.weekly {
                    windows.append(ServiceWindow(
                        id: prefix + "7d", label: label, used: window.effectivePercent, resetsAt: window.resetsAt,
                        duration: MiniMaxUsage.weeklyDuration, marker: true
                    ))
                }
            }
        }

        return ServiceProviderReport(
            id: id,
            state: .connected,
            updated: lastUpdated,
            stale: isStale,
            error: ServiceExportSupport.errorCode(errorMessage),
            windows: windows,
            sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
        )
    }
}

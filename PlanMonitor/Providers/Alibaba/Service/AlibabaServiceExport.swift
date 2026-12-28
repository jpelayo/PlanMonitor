import Foundation

/// Alibaba for the Service: each Token Plan window (`5h`, `7d`, `month`, else `<N><unit>`) with the
/// white marker the dropdown draws, from the same `AlibabaWindow.duration`. Credits are not money
/// and are not exported; the schema is unchanged.
extension AlibabaViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        let state: ServiceState
        let error: String?
        switch (scriptState, lastError) {
        // An outdated script still works, and the dropdown shows its figures: only a missing one is
        // a setup state.
        case (.notInstalled, _):
            state = .setupNeeded
            error = "scriptMissing"
        case (_, let failure?) where failure.needsSetup:
            state = .setupNeeded
            error = Self.serviceCode(failure)
        case (_, let failure):
            state = usage.isEmpty && failure != nil ? .error : .connected
            error = failure.map(Self.serviceCode)
        }
        guard state == .connected else { return ServiceProviderReport(id: id, state: state, error: error) }

        // The plan's own windows only: the virtual week is a zoom of the month, with no quota.
        let windows = usage.windows.map { window in
            ServiceWindow(
                id: window.serviceID,
                used: window.effectivePercent,
                resetsAt: window.resetsAt,
                duration: window.duration,
                marker: true
            )
        }
        return ServiceProviderReport(
            id: id,
            state: .connected,
            updated: lastUpdated,
            stale: isStale,
            error: error,
            windows: windows,
            sessionSeconds: ServiceExportSupport.sessionSeconds(sessionPreferences, sessionTracker)
        )
    }

    private static func serviceCode(_ error: AlibabaRunError) -> String {
        switch error {
        case .scriptMissing: "scriptMissing"
        case .blNotFound: "blNotFound"
        case .nodeNotFound: "nodeNotFound"
        case .notSignedIn: "notSignedIn"
        case .noPlan: "noPlan"
        case .blFailed: "blFailed"
        case .reportChanged: "reportChanged"
        case .timedOut: "timedOut"
        case .launchFailed: "launchFailed"
        }
    }
}

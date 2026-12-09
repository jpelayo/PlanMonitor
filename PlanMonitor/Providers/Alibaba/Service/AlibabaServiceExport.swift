import Foundation

/// Alibaba for the Service: each Token Plan window (`5h`, `7d`, `month`, `virtual_week`, else `<N><unit>`) with the
/// white marker the dropdown draws, from the same `AlibabaWindow.duration`. Credits are not money
/// and are not exported; the schema is unchanged.
extension AlibabaViewModel {
    func serviceReport(id: String) -> ServiceProviderReport {
        let state: ServiceState
        let error: String?
        switch (scriptState, lastError) {
        case (.notInstalled, _), (.outdated, _):
            state = .setupNeeded
            error = "scriptMissing"
        case (.installed, let failure?) where failure.needsSetup:
            state = .setupNeeded
            error = Self.serviceCode(failure)
        case (.installed, let failure):
            state = usage.isEmpty && failure != nil ? .error : .connected
            error = failure.map(Self.serviceCode)
        }
        guard state == .connected else { return ServiceProviderReport(id: id, state: state, error: error) }

        // The virtual week too (`virtual_week`), so get_weekly_pace has Alibaba in its 7-day weeks.
        // No marker (so no expected/pace) where the dropdown draws none: a month whose start is unknown.
        let now = Date()
        let windows = displayedWindows.map { window in
            ServiceWindow(
                id: window.serviceID,
                used: window.effectivePercent,
                resetsAt: window.resetsAt,
                duration: window.duration,
                marker: window.markerDuration(at: now) != nil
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

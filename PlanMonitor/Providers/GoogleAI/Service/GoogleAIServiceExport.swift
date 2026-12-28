import Foundation

/// Google AI for the Service: every bucket agy reports, grouped as agy groups them, with the white
/// marker wherever the dropdown card draws one (a started window of known length). Group and
/// bucket names are Google's product names from agy, the only free text exported. An unstarted
/// window has no reset, as in the dropdown.
extension GoogleAIViewModel {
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

        let windows = usage.shownBuckets.map { bucket in
            ServiceWindow(
                id: bucket.id,
                label: {
                    if case .other = bucket.kind { return bucket.name }
                    return nil
                }(),
                group: bucket.group,
                used: bucket.used * 100,
                resetsAt: bucket.shownReset,
                duration: bucket.kind.duration,
                marker: bucket.kind.duration != nil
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

    private static func serviceCode(_ error: GoogleAIRunError) -> String {
        switch error {
        case .scriptMissing: "scriptMissing"
        case .agyNotFound: "agyNotFound"
        case .agyFailed: "agyFailed"
        case .reportChanged: "reportChanged"
        case .timedOut: "timedOut"
        case .launchFailed: "launchFailed"
        }
    }
}

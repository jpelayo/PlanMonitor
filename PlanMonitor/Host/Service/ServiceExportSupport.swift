import Foundation

/// Shared helpers for the per-provider exports (`Providers/<Name>/Service/<Name>ServiceExport.swift`).
/// Each export is a read of view-model state the dropdown already shows; none fetches anything.
enum ServiceExportSupport {
    static let fiveHours: TimeInterval = 5 * 3600
    static let sevenDays: TimeInterval = 7 * 24 * 3600

    /// Older than three polling intervals reads as stale — the rule OpenCode and Claude-API use.
    static func isStale(lastUpdated: Date?, pollingIntervalMinutes: Int, isDemo: Bool, now: Date = Date()) -> Bool {
        guard let lastUpdated, !isDemo else { return false }
        return now.timeIntervalSince(lastUpdated) > TimeInterval(pollingIntervalMinutes * 60 * 3)
    }

    /// Today's tracked time, only while session tracking is on for that provider.
    static func sessionSeconds(_ preferences: SessionTrackingPreferences, _ tracker: SessionTracker) -> Int? {
        guard preferences.isEnabled else { return nil }
        return Int(tracker.totalSeconds.rounded())
    }

    /// A displayed error, reduced to a fixed code: the message itself never leaves the app.
    static func errorCode(_ message: String?) -> String? {
        message == nil ? nil : "failed"
    }
}

import Foundation
import SwiftUI

/// Alibaba: the Model Studio Token Plan's windows — today a personal plan's monthly one, with its
/// credits — as the user's own `bl` reads them (`bl console call` on the usage API).
///
/// There is no sign-in and nothing in the Keychain: bl keeps its own. The app cannot start bl
/// (sandbox), so a helper script the user installs runs it (`AlibabaScript`, `NSUserUnixTask`).
/// States: no script, no bl, no node, bl signed out, no plan → the setup state, no gauges; bl
/// failing or answering oddly → the last figures kept, stale, with a neutral line.
/// `GoogleAIViewModel`, copied: one module is one namespace.
@MainActor
@Observable
final class AlibabaViewModel {
    private(set) var scriptState: AlibabaScriptState = .notInstalled
    private(set) var usage: AlibabaUsage = .empty
    /// The weekly gauge carved out of the monthly window (`AlibabaVirtualWeek`); nil when the plan
    /// has a real weekly window, no monthly one, or no baseline for this week yet.
    private(set) var virtualWeek: AlibabaWindow?
    private(set) var lastUpdated: Date?
    private(set) var lastError: AlibabaRunError?
    private(set) var isLoading = false
    private(set) var isDemoMode = false
    private(set) var nextRefreshAt: Date?
    /// The setup window's "Test now" / install result line.
    private(set) var setupMessage: String?

    var pollingIntervalMinutes: Int = 5 {
        didSet {
            let seconds = TimeInterval(pollingIntervalMinutes * 60)
            Task { await pollingService.setInterval(seconds) }
        }
    }

    /// What the dropdown, the grouped section and the Service draw: the plan's windows plus the
    /// virtual week, shortest first. The menu bar, severity and session tracker read `usage` only.
    var displayedWindows: [AlibabaWindow] {
        guard let virtualWeek else { return usage.windows }
        return (usage.windows + [virtualWeek]).sorted { $0.sortLength < $1.sortLength }
    }

    /// The figures are shown: a reply has been read and nothing says setup is missing.
    var showsUsage: Bool {
        if isDemoMode { return true }
        if let lastError, lastError.needsSetup { return false }
        return !usage.isEmpty
    }

    /// The dropdown offers setup instead of gauges.
    var needsSetup: Bool {
        if isDemoMode { return false }
        if scriptState == .notInstalled { return true }
        if let lastError, lastError.needsSetup { return true }
        return false
    }

    /// The setup state's own line (bl missing, signed out, no plan…); `nil` for a plain missing script.
    var setupProblem: String? {
        guard !isDemoMode, let lastError, lastError.needsSetup, lastError != .scriptMissing else { return nil }
        return lastError.message
    }

    /// The line shown under the gauges: transient failures only (the setup states have their own UI).
    var errorMessage: String? {
        guard let lastError, !lastError.needsSetup else { return nil }
        return lastError.message
    }

    /// Three missed cycles in a row.
    var isStale: Bool {
        guard let lastUpdated, !isDemoMode else { return false }
        return Date().timeIntervalSince(lastUpdated) > TimeInterval(pollingIntervalMinutes * 60 * 3)
    }

    let sessionPreferences: SessionTrackingPreferences
    let sessionTracker: SessionTracker
    let menuBarText: MenuBarTextPreferences

    private let runner: any AlibabaScriptRunning
    private let pollingService: AlibabaPollingService
    private let snapshotStore: AlibabaSnapshotStore
    private let weekStore: AlibabaWeekBaselineStore
    private var isPolling = false
    private var callbacksInstalled = false

    init(
        defaults: UserDefaults = .standard,
        runner: any AlibabaScriptRunning,
        collectDelay: TimeInterval = AlibabaPollingService.collectDelay
    ) {
        self.runner = runner
        self.pollingService = AlibabaPollingService(runner: runner, collectDelay: collectDelay)
        self.snapshotStore = AlibabaSnapshotStore(defaults: defaults)
        self.weekStore = AlibabaWeekBaselineStore(defaults: defaults)
        self.sessionPreferences = SessionTrackingPreferences(namespace: "alibaba", defaults: defaults)
        self.sessionTracker = SessionTracker(namespace: "alibaba", defaults: defaults)
        self.menuBarText = MenuBarTextPreferences(namespace: "alibaba", defaults: defaults)
    }

    // MARK: - Lifecycle

    func resume() async {
        guard !isDemoMode else { return }
        scriptState = runner.scriptState()
        if usage.isEmpty { restorePersistedSnapshot() }
        await startPolling()
    }

    func suspend() async {
        isPolling = false
        await pollingService.stop()
        nextRefreshAt = nil
    }

    func refreshUsage() async {
        guard !isDemoMode, !isLoading else { return }
        AppRuntimeState.recordBreadcrumb("provider-alibaba-manual-refresh")
        isLoading = true
        scriptState = runner.scriptState()
        await installCallbacksIfNeeded()
        await pollingService.refreshNow()
        isLoading = false
    }

    private func startPolling() async {
        AppRuntimeState.recordBreadcrumb("provider-alibaba-poll-start")
        isPolling = true
        await installCallbacksIfNeeded()
        await pollingService.setInterval(TimeInterval(pollingIntervalMinutes * 60))
        await pollingService.start()
    }

    // MARK: - Setup

    /// The Save dialog, then an immediate run so the user sees whether it works.
    func installScript() async {
        switch AlibabaScriptInstaller.install() {
        case .installed:
            AppRuntimeState.recordBreadcrumb("provider-alibaba-script-installed")
            scriptState = runner.scriptState()
            await testNow()
        case .cancelled:
            break
        case .wrongFolder:
            setupMessage = String(localized: "Save the script in the folder the dialog opens, with its own name.")
        case .failed(let reason):
            setupMessage = reason
        }
    }

    /// Runs the script once, as the setup window's "Test now".
    func testNow() async {
        guard !isDemoMode else { return }
        setupMessage = String(localized: "Running bl…")
        await refreshUsage()
        if let lastError {
            setupMessage = lastError.message
        } else {
            setupMessage = String(localized: "Working: \(usage.windows.count) limits read. You can close this window.")
        }
    }

    func refreshScriptState() {
        scriptState = runner.scriptState()
    }

    var dailySessionFormatted: String? {
        guard sessionPreferences.isEnabled else { return nil }
        return SessionTimeFormatter.line(totalSeconds: sessionTracker.totalSeconds)
    }

    // MARK: - Wiring

    /// Awaited before the first poll, so no reply can arrive before anyone listens.
    private func installCallbacksIfNeeded() async {
        guard !callbacksInstalled else { return }
        callbacksInstalled = true
        await pollingService.setCallbacks(
            onUpdate: { [weak self] usage, fetchedAt in
                Task { @MainActor [weak self] in
                    self?.apply(usage, fetchedAt: fetchedAt)
                }
            },
            onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.apply(error)
                }
            },
            onSchedule: { [weak self] date in
                Task { @MainActor [weak self] in
                    self?.nextRefreshAt = date
                }
            }
        )
    }

    private func apply(_ newUsage: AlibabaUsage, fetchedAt: Date) {
        guard !isDemoMode else { return }
        usage = newUsage
        lastUpdated = fetchedAt
        lastError = nil
        scriptState = runner.scriptState()
        if sessionPreferences.isEnabled {
            sessionTracker.processTick(
                signals: Self.activitySignals(for: newUsage),
                minInterval: sessionPreferences.checkInterval,
                resetHour: sessionPreferences.resetHour
            )
        }
        snapshotStore.save(usage: usage, lastUpdated: fetchedAt)
        updateVirtualWeek(reading: fetchedAt)
    }

    /// With a reading, moves the stored baseline to it; without one (a restored snapshot), only
    /// redraws from the stored baseline, which must be this week's.
    private func updateVirtualWeek(reading: Date? = nil) {
        guard let month = AlibabaVirtualWeek.source(in: usage) else {
            virtualWeek = nil
            return
        }
        let now = reading ?? Date()
        var baseline = weekStore.load()
        if reading != nil {
            baseline = AlibabaVirtualWeek.advance(baseline, month: month, at: now)
            weekStore.save(baseline)
        }
        virtualWeek = baseline.flatMap { AlibabaVirtualWeek.window(month: month, baseline: $0, at: now) }
    }

    /// The used share of each window — counters that only grow within the window, so a reset reads
    /// as a drop rather than as activity. Never a remaining figure.
    static func activitySignals(for usage: AlibabaUsage) -> [ActivitySignal] {
        usage.windows.compactMap { ActivitySignal.percent($0.key, $0.usedFraction * 100) }
    }

    private func apply(_ error: AlibabaRunError) {
        guard !isDemoMode else { return }
        lastError = error
        if error == .scriptMissing { scriptState = .notInstalled }
        AppRuntimeState.recordBreadcrumb("provider-alibaba-run-failed")
    }

    // MARK: - Snapshot persistence

    private func restorePersistedSnapshot() {
        guard let persisted = snapshotStore.load() else { return }
        usage = persisted.usage
        lastUpdated = persisted.lastUpdated
        updateVirtualWeek()
        AppRuntimeState.recordBreadcrumb("provider-alibaba-snapshot-restored")
    }
}

// MARK: - Reviewer mode

extension AlibabaViewModel: DemoCapable {
    func enterDemo() {
        guard !isDemoMode else { return }
        isDemoMode = true
        isPolling = false
        Task { [pollingService] in await pollingService.stop() }
        nextRefreshAt = nil
        let now = Date()
        usage = AlibabaDemoSnapshot.usage(now: now)
        virtualWeek = AlibabaDemoSnapshot.virtualWeek(usage: usage, now: now)
        lastUpdated = now
        lastError = nil
        scriptState = .installed
        sessionTracker.setMockAccumulated(97 * 60) // 1h 37m
    }
}

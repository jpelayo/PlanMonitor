import Foundation
import SwiftUI

/// MiniMax: the Token Plan's 5-hour and weekly windows, read with one pasted Token Plan key
/// (user decision, 2026-12-08: a key, not a web sign-in; global region only).
///
/// The key lifecycle is OpenCode's — pasted into a Connect window, validated by the API before it
/// is stored, a refusal marking it invalid without deleting anything. The plan's tier, expiry and
/// credit are not readable with a key (only the web console has them), so none is shown.
@MainActor
@Observable
final class MiniMaxViewModel {
    private(set) var connectionState: MiniMaxConnectionState = .disconnected
    private(set) var snapshot: MiniMaxSnapshot = .empty
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var lastUpdated: Date?
    private(set) var isDemoMode = false
    private(set) var nextRefreshAt: Date?

    var connectError: String?

    var pollingIntervalMinutes: Int = 5 {
        didSet {
            let seconds = TimeInterval(pollingIntervalMinutes * 60)
            Task { await pollingService.setInterval(seconds) }
        }
    }

    var menuBarDisplay: MiniMaxMenuBarDisplay = .default {
        didSet { defaults.set(menuBarDisplay.rawValue, forKey: "minimax.menuBarDisplay") }
    }

    /// What fills the ring around the menu-bar glyph.
    var ringSource: MiniMaxRingSource = .off {
        didSet { defaults.set(ringSource.rawValue, forKey: "minimax.ringSource") }
    }

    /// `MenuBarLabel.variableValue`: `nil` leaves the ring whole.
    var ringFill: Double? {
        // Connected only: a refused key shows no figures, the ring included.
        guard case .connected = connectionState else { return nil }
        return ringSource.fill(for: snapshot)
    }

    /// Three missed cycles in a row.
    var isStale: Bool {
        guard let lastUpdated, !isDemoMode else { return false }
        if case .invalidKey = connectionState { return true }
        return Date().timeIntervalSince(lastUpdated) > TimeInterval(pollingIntervalMinutes * 60 * 3)
    }

    /// The key's kind and last four characters: the endpoint names no account.
    var identityLabel: String? {
        connectionState.keyPrefix
    }

    let sessionPreferences: SessionTrackingPreferences
    let sessionTracker: SessionTracker
    let menuBarText: MenuBarTextPreferences

    private let defaults: UserDefaults
    private let apiClient: MiniMaxAPIClient
    private let credentialStore: MiniMaxCredentialStore
    private let pollingService: MiniMaxPollingService
    private let snapshotStore: MiniMaxSnapshotStore
    /// The client holds the stored key. False while the Keychain is locked, when the dropdown can
    /// show the cached snapshot as connected but there is nothing to poll with yet.
    private var hasCredential = false
    private var credentialRetryTask: Task<Void, Never>?
    private let credentialRetryDelay: TimeInterval = 60

    init(
        secureStore: any SecureStore,
        defaults: UserDefaults = .standard,
        apiClient: MiniMaxAPIClient = MiniMaxAPIClient()
    ) {
        self.defaults = defaults
        self.apiClient = apiClient
        self.credentialStore = MiniMaxCredentialStore(secureStore: secureStore)
        self.pollingService = MiniMaxPollingService(apiClient: apiClient)
        self.snapshotStore = MiniMaxSnapshotStore(defaults: defaults)
        self.sessionPreferences = SessionTrackingPreferences(namespace: "minimax", defaults: defaults)
        self.sessionTracker = SessionTracker(namespace: "minimax", defaults: defaults)
        self.menuBarText = MenuBarTextPreferences(namespace: "minimax", defaults: defaults)

        // Direct assignment in `init` does not run `didSet`, so restored values are not written back.
        if let raw = defaults.string(forKey: "minimax.menuBarDisplay"),
           let display = MiniMaxMenuBarDisplay(rawValue: raw) {
            menuBarDisplay = display
        }
        if let raw = defaults.string(forKey: "minimax.ringSource"),
           let source = MiniMaxRingSource(rawValue: raw) {
            ringSource = source
        }

        setupCallbacks()
    }

    // MARK: - Lifecycle

    /// Restores the stored key and starts polling; the first poll is the validation. A locked
    /// Keychain is transient — the cached snapshot stays, a retry is scheduled, nothing is deleted.
    func start() async {
        guard !isDemoMode else { return }
        connectionState = .validating
        AppRuntimeState.recordBreadcrumb("provider-minimax-check-credential")

        let stored: MiniMaxAPIKey?
        do {
            stored = try await credentialStore.load()
        } catch {
            AppRuntimeState.recordBreadcrumb("provider-minimax-keychain-unavailable")
            restorePersistedSnapshot()
            connectionState = snapshot.isEmpty ? .disconnected : .connected(keyPrefix: String(localized: "MiniMax key"))
            errorMessage = String(localized: "Keychain is locked. Retrying shortly.")
            scheduleCredentialRetry()
            return
        }

        guard let stored, let prefix = stored.prefix else {
            AppRuntimeState.recordBreadcrumb("provider-minimax-credential-missing")
            connectionState = .disconnected
            snapshotStore.clear()
            return
        }

        AppRuntimeState.recordBreadcrumb("provider-minimax-credential-restored")
        restorePersistedSnapshot()
        await apiClient.setCredential(stored.key)
        hasCredential = true
        connectionState = .connected(keyPrefix: prefix)
        errorMessage = nil
        await startPolling()
    }

    private func scheduleCredentialRetry() {
        credentialRetryTask?.cancel()
        credentialRetryTask = Task { [weak self, credentialRetryDelay] in
            try? await Task.sleep(for: .seconds(credentialRetryDelay))
            guard !Task.isCancelled else { return }
            await self?.start()
        }
    }

    /// Validates and stores a pasted key. Returns true when the connection succeeded. The key is
    /// written only after the API answered for it with a Token Plan.
    func connect(with rawKey: String) async -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        connectError = nil

        guard MiniMaxAPIKey.looksValid(key), let prefix = MiniMaxAPIKey.prefix(of: key) else {
            connectError = String(localized: "That does not look like a MiniMax API key.")
            return false
        }

        isLoading = true
        let previousState = connectionState
        connectionState = .validating
        defer { isLoading = false }

        let usage: MiniMaxUsage
        do {
            usage = try await apiClient.fetchUsage(credential: key)
        } catch {
            connectError = (error as? MiniMaxAPIError)?.errorDescription ?? error.localizedDescription
            connectionState = previousState.hasKey ? previousState : .disconnected
            return false
        }

        do {
            try await credentialStore.save(MiniMaxAPIKey(key: key))
        } catch {
            connectError = error.localizedDescription
            connectionState = previousState.hasKey ? previousState : .disconnected
            return false
        }
        await apiClient.setCredential(key)
        hasCredential = true
        isDemoMode = false
        connectionState = .connected(keyPrefix: prefix)
        errorMessage = nil
        AppRuntimeState.recordBreadcrumb("provider-minimax-connected")
        // A new key may belong to another account: nothing from the previous one carries over.
        snapshot = .empty
        apply(usage, fetchedAt: Date())
        await pollingService.resetSteadyState()
        await startPolling()
        return true
    }

    func refreshUsage() async {
        guard connectionState.hasKey, !isDemoMode, !isLoading else { return }
        AppRuntimeState.recordBreadcrumb("provider-minimax-manual-refresh")
        isLoading = true
        await pollingService.refreshNow()
        isLoading = false
    }

    func suspend() async {
        credentialRetryTask?.cancel()
        credentialRetryTask = nil
        await pollingService.stop()
        nextRefreshAt = nil
    }

    func resume() async {
        guard !isDemoMode else { return }
        if hasCredential, case .connected = connectionState {
            await startPolling()
        } else {
            await start()
        }
    }

    /// Deletes only PlanMonitor's copy of the key. It stays valid at MiniMax.
    func disconnect() async {
        AppRuntimeState.recordBreadcrumb("provider-minimax-disconnect")
        credentialRetryTask?.cancel()
        credentialRetryTask = nil
        await pollingService.stop()
        await pollingService.resetSteadyState()
        await credentialStore.clear()
        await apiClient.setCredential(nil)
        hasCredential = false
        connectionState = .disconnected
        snapshot = .empty
        lastUpdated = nil
        errorMessage = nil
        isDemoMode = false
        nextRefreshAt = nil
        snapshotStore.clear()
        CacheJanitor.cleanupTransientCaches(reason: "minimax-disconnect")
    }

    private func startPolling() async {
        AppRuntimeState.recordBreadcrumb("provider-minimax-poll-start")
        await pollingService.setInterval(TimeInterval(pollingIntervalMinutes * 60))
        await pollingService.start()
    }

    var dailySessionFormatted: String? {
        guard sessionPreferences.isEnabled else { return nil }
        return SessionTimeFormatter.line(totalSeconds: sessionTracker.totalSeconds)
    }

    // MARK: - Wiring

    /// Captures `self` weakly in the outer task as well — the inner closures' `[weak self]` would
    /// otherwise sit inside an implicit strong capture.
    private func setupCallbacks() {
        Task { [weak self, pollingService] in
            guard self != nil else { return }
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
    }

    private func apply(_ usage: MiniMaxUsage, fetchedAt: Date) {
        guard !isDemoMode else { return }
        snapshot = MiniMaxSnapshot(usage: usage, fetchedAt: fetchedAt)
        lastUpdated = fetchedAt
        errorMessage = nil
        if sessionPreferences.isEnabled {
            sessionTracker.processTick(
                signals: Self.activitySignals(for: snapshot),
                minInterval: sessionPreferences.checkInterval,
                resetHour: sessionPreferences.resetHour
            )
        }
        persistSnapshot()
    }

    /// Counters that only grow within their window — the used percentages — so a reset reads as a
    /// drop rather than as activity.
    static func activitySignals(for snapshot: MiniMaxSnapshot) -> [ActivitySignal] {
        (snapshot.usage?.models ?? []).flatMap { model in
            [
                ActivitySignal.percent("\(model.name).fiveHour", model.fiveHour?.usedPercent),
                ActivitySignal.percent("\(model.name).weekly", model.weekly?.usedPercent)
            ].compactMap { $0 }
        }
    }

    private func apply(_ error: MiniMaxAPIError) {
        guard !isDemoMode else { return }
        errorMessage = error.errorDescription
        guard !error.isTransient, let prefix = connectionState.keyPrefix else { return }
        // The key itself was refused: polling it again cannot succeed. Everything stays — the
        // snapshot, marked stale, and the key — until the user replaces or removes it.
        AppRuntimeState.recordBreadcrumb("provider-minimax-key-rejected")
        connectionState = .invalidKey(keyPrefix: prefix, reason: error.errorDescription ?? "")
        Task { [pollingService] in await pollingService.stop() }
        nextRefreshAt = nil
    }

    // MARK: - Snapshot persistence

    private func restorePersistedSnapshot() {
        guard let persisted = snapshotStore.load() else { return }
        snapshot = persisted.snapshot
        lastUpdated = persisted.lastUpdated
        AppRuntimeState.recordBreadcrumb("provider-minimax-snapshot-restored")
    }

    private func persistSnapshot() {
        guard !isDemoMode, let lastUpdated else { return }
        snapshotStore.save(snapshot: snapshot, lastUpdated: lastUpdated)
    }
}

// MARK: - Reviewer mode

extension MiniMaxViewModel: DemoCapable {
    func enterDemo() {
        guard !isDemoMode else { return }
        isDemoMode = true
        credentialRetryTask?.cancel()
        credentialRetryTask = nil
        Task { [pollingService] in await pollingService.stop() }
        nextRefreshAt = nil

        let now = Date()
        connectionState = .connected(keyPrefix: MiniMaxDemoSnapshot.keyPrefix)
        snapshot = MiniMaxDemoSnapshot.snapshot(now: now)
        lastUpdated = now
        errorMessage = nil
        sessionTracker.setMockAccumulated(52 * 60) // 52m
    }
}

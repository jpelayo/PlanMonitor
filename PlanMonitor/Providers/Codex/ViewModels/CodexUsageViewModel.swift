//
//  CodexUsageViewModel.swift
//  PlanTracker
//

import Foundation
import SwiftUI

@MainActor
@Observable
final class CodexUsageViewModel {
    private(set) var authState: CodexAuthState = .unknown
    private(set) var usageData: CodexUsageData = .empty
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var lastUpdated: Date?
    private(set) var isDemoMode = false
    private(set) var codexSystemStatus: CodexSystemStatus = .degraded
    private(set) var codexStatusSourceUpdatedAt: Date?

    // MARK: Terminal route ("Get usage by terminal", 2026-12-09)
    //
    // Terminal first, web as backup (user decision): while the terminal script answers, it feeds
    // the gauges and the web poller is paused — the web session is kept, never logged out. When the
    // terminal fails and the web session is signed in, web polling resumes until the terminal
    // answers again. With no script installed the web route runs exactly as before.

    private(set) var terminalScriptState: CodexTerminalScriptState = .notInstalled
    private(set) var terminalError: CodexTerminalError?
    /// The terminal's last run succeeded.
    private(set) var terminalHealthy = false
    /// Which route supplied the figures on show.
    private(set) var usageSource: CodexUsageSource = .web
    /// The terminal setup window's "Test now" / install result line.
    private(set) var terminalSetupMessage: String?
    /// What the last manual Refresh brought, for the Service's `refresh`; `nil` while one runs.
    @ObservationIgnored private(set) var refreshOutcome: ManualRefreshOutcome?
    private var webPaused = false
    private var webNextRefreshAt: Date?
    private var terminalNextRefreshAt: Date?

    /// The footer's countdown: whichever route is polling.
    var nextRefreshAt: Date? {
        if terminalHealthy || webPaused { return terminalNextRefreshAt }
        return webNextRefreshAt ?? terminalNextRefreshAt
    }

    /// The terminal is what is feeding the gauges: its last run worked, or it failed only
    /// transiently while its figures are still the ones shown.
    var terminalConnected: Bool {
        guard !isDemoMode else { return false }
        if terminalHealthy { return true }
        if let terminalError, terminalError.isTransient, usageSource == .terminal, usageData.hasUsageLimits { return true }
        return false
    }

    /// Gauges, or the sign-in screen: signed in on the web, or fed by the terminal.
    var isConnected: Bool {
        authState.isAuthenticated || terminalConnected
    }

    /// The terminal's setup problem worth showing on the signed-out screen (codex missing, codex
    /// signed out); nil for a plain missing script.
    var terminalSetupProblem: String? {
        guard let terminalError, terminalError.needsSetup, terminalError != .scriptMissing else { return nil }
        return terminalError.message
    }

    /// The red line under the gauges: the web route's message, or the terminal's while it is the
    /// source and the web is not backing it up.
    var statusMessage: String? {
        if usageSource == .terminal, !authState.isAuthenticated, let terminalError, terminalError.isTransient {
            return terminalError.message
        }
        return errorMessage
    }

    private let snapshotStore: PersistedUsageSnapshotStore
    private var isRecoveringAuth = false
    private var lastAuthRecoveryAttemptAt: Date?
    private let authRecoveryCooldown: TimeInterval = 60
    private let credentialRetryDelay: TimeInterval = 60
    private let codexStatusRefreshInterval: TimeInterval = 5 * 60
    private let codexStatusSignalWindow: TimeInterval = 24 * 60 * 60
    private var isFetchingCodexStatus = false
    private var lastCodexStatusFetchAt: Date?

    var pollingIntervalMinutes: Int = 5 {
        didSet {
            let seconds = TimeInterval(pollingIntervalMinutes * 60)
            Task { await pollingService.setPollingInterval(seconds) }
            Task { await terminalPollingService.setInterval(seconds) }
        }
    }

    var showRemainingPercent: Bool = true

    /// Reveals limits found outside Codex's own rate-limit containers — ChatGPT's `chatpass`
    /// windows, for one. Off by default: the parser recognises the shape of a usage counter,
    /// not what it counts, so a stranger gets a gauge only when the user asks for it.
    var showHiddenGauges: Bool = false {
        didSet {
            guard showHiddenGauges != oldValue else { return }
            defaults.set(showHiddenGauges, forKey: "codex.showHiddenGauges")
            let show = showHiddenGauges
            Task { await pollingService.setShowHiddenGauges(show) }
        }
    }

    let sessionPreferences: SessionTrackingPreferences
    let sessionTracker: SessionTracker
    let menuBarText: MenuBarTextPreferences

    private let defaults: UserDefaults
    private let apiClient: OpenAIAPIClient
    private let authService: CodexAuthenticationService
    private let pollingService: CodexUsagePollingService
    private let cookieManager: CodexWebViewCookieManager
    private let codexStatusService: CodexStatusService
    private let terminalRunner: any CodexTerminalRunning
    private let terminalPollingService: CodexTerminalPollingService
    private var terminalCallbacksInstalled = false

    private var identityTask: Task<Void, Never>?
    private var cookiePersistTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var credentialRetryTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?

    init(
        secureStore: any SecureStore,
        defaults: UserDefaults = .standard,
        apiClient: OpenAIAPIClient = OpenAIAPIClient(),
        terminalRunner: any CodexTerminalRunning = NullCodexTerminalRunner(),
        terminalCollectDelay: TimeInterval = CodexTerminalPollingService.collectDelay
    ) {
        self.defaults = defaults
        self.apiClient = apiClient
        self.terminalRunner = terminalRunner
        self.terminalPollingService = CodexTerminalPollingService(runner: terminalRunner, collectDelay: terminalCollectDelay)
        self.authService = CodexAuthenticationService(
            credentialStore: CodexCredentialStore(secureStore: secureStore),
            apiClient: apiClient,
            defaults: defaults
        )
        self.pollingService = CodexUsagePollingService(apiClient: apiClient)
        self.cookieManager = CodexWebViewCookieManager()
        self.codexStatusService = CodexStatusService()
        self.snapshotStore = PersistedUsageSnapshotStore(defaults: defaults)
        self.sessionPreferences = SessionTrackingPreferences(namespace: "codex", defaults: defaults)
        self.sessionTracker = SessionTracker(namespace: "codex", defaults: defaults)
        self.menuBarText = MenuBarTextPreferences(namespace: "codex", defaults: defaults)

        // Direct assignment in `init` does not run `didSet`, so the restored value is not
        // written back; the service is told separately.
        showHiddenGauges = defaults.bool(forKey: "codex.showHiddenGauges")

        restorePersistedSnapshot()
        setupPollingCallbacks()

        let show = showHiddenGauges
        Task { [pollingService] in await pollingService.setShowHiddenGauges(show) }
    }

    private func setupPollingCallbacks() {
        Task {
            await pollingService.setCallbacks(
                onUsageUpdate: { [weak self] usage in
                    Task { @MainActor [weak self] in
                        self?.apply(usage)
                    }
                },
                onError: { [weak self] error in
                    Task { @MainActor [weak self] in
                        self?.handleError(error)
                    }
                },
                onSchedule: { [weak self] date in
                    Task { @MainActor [weak self] in
                        self?.webNextRefreshAt = date
                    }
                }
            )
        }
    }

    private func apply(_ usage: CodexUsageData, source: CodexUsageSource = .web) {
        guard !isDemoMode else { return }
        // A web reply that lands after the terminal took over is late: the terminal's figures win.
        if source == .web, terminalHealthy { return }
        let usageChanged = usageData != usage || usageSource != source
        usageSource = source
        usageData = usage
        lastUpdated = Date()
        errorMessage = nil
        if sessionPreferences.isEnabled {
            sessionTracker.processTick(
                signals: [
                    .percent("fiveHour", usage.fiveHourUtilization),
                    .minorUnits("prepaid", usage.prepaidCreditsRemaining),
                    .minorUnits("overage", usage.overageUsedCredits)
                ].compactMap { $0 },
                minInterval: sessionPreferences.checkInterval,
                resetHour: sessionPreferences.resetHour
            )
        }
        if usageChanged {
            persistUsageSnapshot()
        }
        if source == .web {
            cookiePersistTask?.cancel()
            cookiePersistTask = Task { [weak self] in
                await self?.authService.persistCurrentSessionCookiesIfNeeded()
            }
        }
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            await self?.refreshCodexStatus(force: false)
        }
    }

    func checkAuthentication() async {
        guard !isDemoMode else { return }
        isLoading = true
        authState = .unknown
        AppRuntimeState.recordBreadcrumb("provider-codex-check-authentication")

        switch await authService.restoreStoredSession() {
        case .restored(let identity):
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-restored-keychain")
            authState = .restoring(email: identity)
            errorMessage = nil
            await startPolling()
            isLoading = false
            identityTask?.cancel()
            identityTask = Task { [weak self] in
                await self?.refreshRestoredIdentity()
            }
            return
        case .unavailable:
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-keychain-unavailable")
            authState = .restoring(email: nil)
            isLoading = false
            scheduleCredentialRetry()
            return
        case .absent:
            break
        }

        if let cookieString = await cookieManager.extractSessionCookies() {
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-restored-webview")
            _ = await handleLoginSuccess(sessionCookies: cookieString)
            isLoading = false
            return
        }

        AppRuntimeState.recordBreadcrumb("provider-codex-auth-missing")
        authState = .unauthenticated
        isLoading = false
    }

    private func scheduleCredentialRetry() {
        credentialRetryTask?.cancel()
        credentialRetryTask = Task { [weak self, credentialRetryDelay] in
            try? await Task.sleep(for: .seconds(credentialRetryDelay))
            guard !Task.isCancelled else { return }
            await self?.checkAuthentication()
        }
    }

    private func refreshRestoredIdentity() async {
        do {
            let email = try await authService.refreshCachedIdentity()
            guard authState.isAuthenticated, !Task.isCancelled else { return }
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-identity-refreshed")
            authState = .authenticated(email: email)
            await authService.persistCurrentSessionCookiesIfNeeded()
        } catch let error as OpenAIAPIClient.APIError {
            switch error {
            case .unauthorized, .forbidden:
                handleError(error)
            default:
                break
            }
        } catch {
            // Malformed or transient: keep the restored state.
        }
    }

    func handleLoginSuccess(sessionCookies: String) async -> Bool {
        isLoading = true
        authState = .authenticating

        do {
            try await authService.saveSessionCookies(sessionCookies)
            let email = try await authService.validateSession()
            AppRuntimeState.recordBreadcrumb("provider-codex-login-success")
            isDemoMode = false
            authState = .authenticated(email: email)
            await startPolling()
            isLoading = false
            return true
        } catch {
            handleError(error)
            authState = .unauthenticated
            isLoading = false
            return false
        }
    }

    func logout() async {
        AppRuntimeState.recordBreadcrumb("provider-codex-logout")
        cancelBackgroundWork()
        await pollingService.stopPolling()
        await pollingService.resetSteadyState()
        try? await authService.clearCredentials()

        // Also clear WebView cookies
        await cookieManager.clearSessionCookies()

        authState = .unauthenticated
        errorMessage = nil
        isDemoMode = false
        webNextRefreshAt = nil
        // Logging out ends the web session only; figures the terminal supplies stay.
        if !terminalConnected {
            usageData = .empty
            lastUpdated = nil
            snapshotStore.clear()
        }
        CacheJanitor.cleanupTransientCaches(reason: "codex-logout")
    }

    func refreshUsage() async {
        guard isConnected || terminalScriptState != .notInstalled, !isDemoMode, !isLoading else { return }
        AppRuntimeState.recordBreadcrumb("provider-codex-manual-refresh")
        isLoading = true
        refreshOutcome = nil
        var outcome: ManualRefreshOutcome?
        if terminalScriptState != .notInstalled {
            terminalScriptState = terminalRunner.scriptState()
            await installTerminalCallbacksIfNeeded()
            outcome = await terminalPollingService.refreshNow()
            // The callbacks land on the main actor after the run; let them before deciding.
            await Task.yield()
        }
        if authState.isAuthenticated, !terminalHealthy {
            // The web is the backup: what it reads from here on decides, not the terminal's failure.
            outcome = .new(from: Date())
            await pollingService.fetchUsage(forceMetadataRefresh: true)
            // The manual fetch just did this cycle's work, so restart the pending sleep: the next
            // automatic poll is a full interval away and the footer countdown says so.
            await pollingService.restartCycle()
        }
        await refreshCodexStatus(force: true)
        refreshOutcome = outcome
        isLoading = false
    }

    func suspend() async {
        cancelBackgroundWork()
        await pollingService.stopPolling()
        await terminalPollingService.stop()
        webNextRefreshAt = nil
        terminalNextRefreshAt = nil
    }

    func resume() async {
        guard !isDemoMode else { return }
        await startTerminalIfInstalled()
        if authState.isAuthenticated {
            await startPolling()
        } else {
            await checkAuthentication()
        }
    }

    // MARK: - Terminal route

    /// Starts the terminal poller when the script is there and it is not already running.
    private func startTerminalIfInstalled() async {
        terminalScriptState = terminalRunner.scriptState()
        guard terminalScriptState != .notInstalled, !isDemoMode else { return }
        guard await !terminalPollingService.isRunning else { return }
        AppRuntimeState.recordBreadcrumb("provider-codex-terminal-poll-start")
        await installTerminalCallbacksIfNeeded()
        await terminalPollingService.setInterval(TimeInterval(pollingIntervalMinutes * 60))
        await terminalPollingService.start()
    }

    /// Awaited before the first run, so no reply can arrive before anyone listens.
    private func installTerminalCallbacksIfNeeded() async {
        guard !terminalCallbacksInstalled else { return }
        terminalCallbacksInstalled = true
        await terminalPollingService.setCallbacks(
            onUpdate: { [weak self] usage in
                Task { @MainActor [weak self] in
                    self?.applyTerminal(usage)
                }
            },
            onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.applyTerminal(error)
                }
            },
            onSchedule: { [weak self] date in
                Task { @MainActor [weak self] in
                    self?.terminalNextRefreshAt = date
                }
            }
        )
    }

    private func applyTerminal(_ usage: CodexUsageData) {
        guard !isDemoMode else { return }
        terminalError = nil
        terminalHealthy = true
        terminalScriptState = terminalRunner.scriptState()
        if !webPaused {
            // Terminal first: the web poller rests while the terminal answers. The session stays.
            webPaused = true
            webNextRefreshAt = nil
            Task { [pollingService] in await pollingService.stopPolling() }
        }
        apply(usage, source: .terminal)
    }

    private func applyTerminal(_ error: CodexTerminalError) {
        guard !isDemoMode else { return }
        terminalError = error
        terminalHealthy = false
        if error == .scriptMissing { terminalScriptState = .notInstalled }
        AppRuntimeState.recordBreadcrumb("provider-codex-terminal-run-failed")
        if webPaused {
            // Web as backup: resume it, which fetches at once, until the terminal answers again.
            webPaused = false
            if authState.isAuthenticated {
                Task { [weak self] in await self?.startPolling() }
            }
        }
    }

    /// The Save dialog, then an immediate run so the user sees whether it works.
    func installTerminalScript() async {
        switch CodexTerminalInstaller.install() {
        case .installed:
            AppRuntimeState.recordBreadcrumb("provider-codex-terminal-script-installed")
            terminalScriptState = terminalRunner.scriptState()
            await testTerminal()
        case .cancelled:
            break
        case .wrongFolder:
            terminalSetupMessage = String(localized: "Save the script in the folder the dialog opens, with its own name.")
        case .failed(let reason):
            terminalSetupMessage = reason
        }
    }

    /// Runs the script now, as the setup window's "Test now", and starts the terminal poller.
    func testTerminal() async {
        guard !isDemoMode else { return }
        terminalSetupMessage = String(localized: "Running codex…")
        terminalScriptState = terminalRunner.scriptState()
        await installTerminalCallbacksIfNeeded()
        await terminalPollingService.refreshNow()
        await Task.yield()
        await startTerminalIfInstalled()
        if let terminalError {
            terminalSetupMessage = terminalError.message
        } else {
            let count = [
                usageData.fiveHourUtilization, usageData.sevenDayUtilization,
                usageData.sevenDayOpusUtilization, usageData.sevenDaySonnetUtilization
            ].compactMap { $0 }.count
            terminalSetupMessage = String(localized: "Working: \(count) limits read. You can close this window.")
        }
    }

    /// Re-reads the script's state (Settings, the setup window) and starts the poller if the
    /// script has appeared.
    func refreshTerminalScriptState() {
        terminalScriptState = terminalRunner.scriptState()
        if terminalScriptState != .notInstalled {
            Task { [weak self] in await self?.startTerminalIfInstalled() }
        }
    }

    private func cancelBackgroundWork() {
        identityTask?.cancel()
        cookiePersistTask?.cancel()
        recoveryTask?.cancel()
        credentialRetryTask?.cancel()
        statusTask?.cancel()
        identityTask = nil
        cookiePersistTask = nil
        recoveryTask = nil
        credentialRetryTask = nil
        statusTask = nil
    }

    private func startPolling() async {
        // Terminal first: while it answers, the web poller stays paused (the session is kept).
        if terminalHealthy {
            webPaused = true
            await refreshCodexStatus(force: true)
            return
        }
        AppRuntimeState.recordBreadcrumb("provider-codex-poll-start")
        let interval = TimeInterval(pollingIntervalMinutes * 60)
        await pollingService.setPollingInterval(interval)
        await pollingService.startPolling()
        await refreshCodexStatus(force: true)
    }

    var displayedCodexSystemStatus: CodexSystemStatus {
        guard let status = visibleCodexSystemStatus else {
            return .operational
        }
        return status
    }

    var visibleCodexSystemStatus: CodexSystemStatus? {
        guard let sourceUpdatedAt = codexStatusSourceUpdatedAt else {
            return nil
        }
        guard isUsableCodexStatusTimestamp(sourceUpdatedAt) else {
            return nil
        }
        switch codexSystemStatus {
        case .operational:
            return nil
        case .degraded, .outage:
            return codexSystemStatus
        }
    }

    private func refreshCodexStatus(force: Bool) async {
        guard !isDemoMode else { return }
        let now = Date()
        if !force,
           let lastFetch = lastCodexStatusFetchAt,
           now.timeIntervalSince(lastFetch) < codexStatusRefreshInterval {
            return
        }

        guard !isFetchingCodexStatus else { return }
        isFetchingCodexStatus = true
        lastCodexStatusFetchAt = now
        defer { isFetchingCodexStatus = false }

        do {
            let snapshot = try await codexStatusService.fetchStatus()
            guard !Task.isCancelled else { return }
            codexSystemStatus = snapshot.status
            // Deliberately *not* guarded against a backwards-moving `page.updated_at`: Statuspage
            // reports it as the last edit to the page, not the last change in incident state, so it
            // jumps backwards when an incident clears (observed 2026-09-04: an active "minor" carried
            // a same-day stamp, the following "none" carried one from 2026-07-09). A monotonic guard
            // therefore discards the recovery and latches "degraded" until the freshness window
            // expires. The request is uncached and authoritative, so the snapshot is dated by when we
            // fetched it, and the window then means "we have reached the status API within a day".
            codexStatusSourceUpdatedAt = snapshot.fetchedAt
        } catch {
            // Keep previous status value on transient failures.
        }
    }

    private func isUsableCodexStatusTimestamp(_ sourceUpdatedAt: Date) -> Bool {
        let now = Date()
        if sourceUpdatedAt > now.addingTimeInterval(120) {
            return false
        }
        return now.timeIntervalSince(sourceUpdatedAt) <= codexStatusSignalWindow
    }

    var dailySessionFormatted: String? {
        guard sessionPreferences.isEnabled else { return nil }
        return SessionTimeFormatter.line(totalSeconds: sessionTracker.totalSeconds)
    }

    private func handleError(_ error: Error) {
        if let apiError = error as? OpenAIAPIClient.APIError {
            switch apiError {
            case .unauthorized, .forbidden:
                recoveryTask?.cancel()
                recoveryTask = Task { @MainActor [weak self] in
                    await self?.recoverFromAuthorizationFailure(apiError)
                }
            default:
                setNonCriticalErrorMessage(apiError.errorDescription)
            }
        } else {
            setNonCriticalErrorMessage(error.localizedDescription)
        }
    }

    private func recoverFromAuthorizationFailure(_ apiError: OpenAIAPIClient.APIError) async {
        if case .authenticating = authState {
            errorMessage = apiError.errorDescription
            return
        }

        guard canAttemptAuthRecovery else {
            showUnconfirmedSession(apiError)
            return
        }

        isRecoveringAuth = true
        defer {
            isRecoveringAuth = false
            lastAuthRecoveryAttemptAt = Date()
        }

        AppRuntimeState.recordBreadcrumb("provider-codex-auth-recovery-start")

        let stored = await recoverUsingStoredSession()
        if stored == .recovered {
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-recovery-stored-session")
            errorMessage = nil
            return
        }

        let webView = await recoverUsingWebViewCookies()
        if webView == .recovered {
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-recovery-webview-cookies")
            errorMessage = nil
            return
        }

        switch RecoveryOutcome.combine(stored, webView) {
        case .recovered:
            errorMessage = nil
        case .rejected:
            // Both ways of reading said no: the session is over. Shown signed out — Sign In,
            // no gauges — never as old gauges under "Session expired". Credentials and the
            // on-disk snapshot stay until the user signs out or in again, as for Claude-API.
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-recovery-rejected")
            await pollingService.stopPolling()
            webNextRefreshAt = nil
            authState = .unauthenticated
            if !terminalConnected { usageData = .empty }
            errorMessage = apiError.errorDescription
        case .inconclusive:
            AppRuntimeState.recordBreadcrumb("provider-codex-auth-recovery-failed")
            showUnconfirmedSession(apiError)
        }
    }

    /// Unproven either way — network, a locked Keychain, the cooldown. A signed-in user keeps
    /// the gauges with a neutral line; the expiry text belongs only to the signed-out screen.
    private func showUnconfirmedSession(_ apiError: OpenAIAPIClient.APIError) {
        if authState.isAuthenticated {
            errorMessage = String(localized: "Couldn't confirm the session. Retrying shortly.")
        } else {
            authState = .unauthenticated
            errorMessage = apiError.errorDescription
        }
    }

    /// What one recovery attempt proved. `rejected` means the identity endpoint said no, or there
    /// was nothing to read with; anything else that failed is `inconclusive`.
    enum RecoveryOutcome: Equatable {
        case recovered
        case rejected
        case inconclusive

        static func combine(_ first: Self, _ second: Self) -> Self {
            if first == .recovered || second == .recovered { return .recovered }
            if first == .inconclusive || second == .inconclusive { return .inconclusive }
            return .rejected
        }

        static func failure(_ error: Error) -> Self {
            switch error as? OpenAIAPIClient.APIError {
            case .unauthorized?, .forbidden?, .noSessionCookies?: .rejected
            default: .inconclusive
            }
        }
    }

    private var canAttemptAuthRecovery: Bool {
        guard !isRecoveringAuth else { return false }
        guard let lastAttempt = lastAuthRecoveryAttemptAt else { return true }
        return Date().timeIntervalSince(lastAttempt) >= authRecoveryCooldown
    }

    private func recoverUsingStoredSession() async -> RecoveryOutcome {
        let identity: String?
        switch await authService.restoreStoredSession() {
        case .restored(let label): identity = label
        case .absent: return .rejected
        case .unavailable: return .inconclusive
        }

        if let identity, !authState.isAuthenticated {
            authState = .restoring(email: identity)
        }

        do {
            let email = try await authService.refreshCachedIdentity(forceRefresh: true)
            authState = .authenticated(email: email)
            await authService.persistCurrentSessionCookiesIfNeeded()
            return .recovered
        } catch {
            return .failure(error)
        }
    }

    private func recoverUsingWebViewCookies() async -> RecoveryOutcome {
        guard let cookieString = await cookieManager.extractSessionCookies() else {
            return .rejected
        }

        do {
            try await authService.saveSessionCookies(cookieString)
            let email = try await authService.validateSession()
            authState = .authenticated(email: email)
            await authService.persistCurrentSessionCookiesIfNeeded()
            return .recovered
        } catch {
            return .failure(error)
        }
    }

    private func setNonCriticalErrorMessage(_ message: String?) {
        guard shouldShowNonCriticalError else {
            errorMessage = nil
            return
        }
        errorMessage = message
    }

    private var shouldShowNonCriticalError: Bool {
        if case .authenticating = authState {
            return true
        }
        return usageData == .empty && lastUpdated == nil
    }

    func handleMemoryPressure(_ level: AppMemoryPressureLevel) async {
        guard authState.isAuthenticated else { return }
        await pollingService.handleMemoryPressure(level)
    }

    private func restorePersistedSnapshot() {
        guard let snapshot = snapshotStore.load() else { return }
        usageData = snapshot.usageData
        lastUpdated = snapshot.lastUpdated
        AppRuntimeState.recordBreadcrumb("provider-codex-snapshot-restored")
    }

    private func persistUsageSnapshot() {
        guard !isDemoMode else { return }
        snapshotStore.save(usageData: usageData, lastUpdated: lastUpdated)
    }
}

// MARK: - Reviewer mode

extension CodexUsageViewModel: DemoCapable {
    func enterDemo() {
        guard !isDemoMode else { return }
        isDemoMode = true
        cancelBackgroundWork()
        Task { await pollingService.stopPolling() }
        Task { [terminalPollingService] in await terminalPollingService.stop() }
        webNextRefreshAt = nil
        terminalNextRefreshAt = nil
        usageSource = .web
        authState = .authenticated(email: "demo@example.com")

        let now = Date()
        let fiveHourReset = now.addingTimeInterval(3 * 3600) // 3 hours from now
        let sevenDayReset = now.addingTimeInterval(4 * 24 * 3600) // 4 days from now

        usageData = CodexUsageData(
            fiveHourUtilization: 42.0,
            fiveHourResetsAt: fiveHourReset,
            sevenDayUtilization: 67.5,
            sevenDayResetsAt: sevenDayReset,
            sevenDayOpusUtilization: 23.0,
            sevenDayOpusResetsAt: sevenDayReset,
            sevenDayOpusName: "Code Review",
            sevenDaySonnetUtilization: 81.2,
            sevenDaySonnetResetsAt: sevenDayReset,
            sevenDaySonnetName: "Additional Weekly Limit",
            extraUsageUtilization: 15.5,
            extraUsageResetsAt: sevenDayReset,
            extraUsageName: "Additional Limit",
            planTier: .pro,
            prepaidCreditsRemaining: 4280,  // $42.80
            prepaidCreditsTotal: 5000,      // $50.00
            prepaidCreditsCurrency: "USD",
            prepaidAutoReloadEnabled: false,
            overageMonthlyLimit: 5000,      // $50.00
            overageUsedCredits: 1359,       // $13.59
            overageCurrency: "USD",
            overageEnabled: true,
            overageOutOfCredits: false,
            resetCreditsAvailable: 4
        )

        lastUpdated = now
        errorMessage = nil
        codexSystemStatus = .operational
        codexStatusSourceUpdatedAt = now
        sessionTracker.setMockAccumulated(83 * 60) // 1h 23m
    }
}

// MARK: - Snapshot persistence

private struct PersistedUsageSnapshot: Codable {
    let schemaVersion: Int
    let providerID: ProviderID
    let usageData: CodexUsageData
    let lastUpdated: Date?
    let savedAt: Date
}

/// The shape written before the envelope carried a version and provider.
private struct LegacyPersistedUsageSnapshot: Codable {
    let usageData: CodexUsageData
    let lastUpdated: Date?
    let savedAt: Date
}

private struct PersistedUsageSnapshotStore {
    private let defaults: UserDefaults
    private let key = "codex.persistedUsageSnapshot.v2"
    private let legacyKey = "codex.persistedUsageSnapshot.v1"

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func load() -> PersistedUsageSnapshot? {
        if let data = defaults.data(forKey: key),
           let snapshot = try? JSONDecoder().decode(PersistedUsageSnapshot.self, from: data),
           snapshot.schemaVersion == 2,
           snapshot.providerID == .codex {
            return snapshot
        }

        guard let data = defaults.data(forKey: legacyKey),
              let legacy = try? JSONDecoder().decode(LegacyPersistedUsageSnapshot.self, from: data) else {
            return nil
        }
        let migrated = PersistedUsageSnapshot(
            schemaVersion: 2,
            providerID: .codex,
            usageData: legacy.usageData,
            lastUpdated: legacy.lastUpdated,
            savedAt: legacy.savedAt
        )
        if let migratedData = try? JSONEncoder().encode(migrated) {
            defaults.set(migratedData, forKey: key)
        }
        return migrated
    }

    func save(usageData: CodexUsageData, lastUpdated: Date?) {
        guard usageData != .empty else {
            clear()
            return
        }

        let snapshot = PersistedUsageSnapshot(
            schemaVersion: 2,
            providerID: .codex,
            usageData: usageData,
            lastUpdated: lastUpdated,
            savedAt: Date()
        )

        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: legacyKey)
    }
}

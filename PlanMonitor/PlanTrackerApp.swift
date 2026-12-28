//
//  PlanTrackerApp.swift
//  PlanTracker
//
//  Copyright © 2025 Intelligent Computing OU. All rights reserved.
//

import AppKit
import os
import SwiftUI

/// The SwiftUI app owns only the Settings scene. The nine menu-bar items are AppKit
/// `NSStatusItem`s (see `StatusItemController`) so their digits are real, adaptive text; the
/// sign-in and connect windows are `NSWindow`s hosted through `WindowRouter`.
@main
struct PlanTrackerApp: App {
    @NSApplicationDelegateAdaptor(PlanTrackerAppDelegate.self) private var appDelegate
    @State private var viewModel: ClaudeUsageViewModel
    @State private var codexViewModel: CodexUsageViewModel
    @State private var grokViewModel: GrokUsageViewModel
    @State private var openRouterViewModel: OpenRouterBudgetViewModel
    @State private var claudeAPIViewModel: ClaudePlatformViewModel
    @State private var openCodeViewModel: OpenCodeViewModel
    @State private var googleAIViewModel: GoogleAIViewModel
    @State private var miniMaxViewModel: MiniMaxViewModel
    @State private var alibabaViewModel: AlibabaViewModel
    @State private var enabledProviders: EnabledProviders
    @State private var preferences: GlobalPreferences
    @State private var statusItems: StatusItemController
    @State private var service: ServiceController

    init() {
        let launch = AppLaunchContext.current

        // A second instance must exit before it touches any shared state.
        if !launch.isTestHost {
            Self.terminateIfSecondaryInstance()
        }

        // One composition root. Under the test host or UI tests nothing here may reach the
        // user's Keychain, preferences, or login item.
        let secureStore: any SecureStore = launch.isIsolated ? InMemorySecureStore() : KeychainSecureStore()
        let defaults: UserDefaults = launch.isIsolated
            ? UserDefaults(suiteName: "com.infinitecontext.plantracker.isolated.\(ProcessInfo.processInfo.processIdentifier)") ?? .standard
            : .standard
        let groupDefaults: UserDefaults? = launch.isIsolated ? defaults : nil

        if !launch.isIsolated {
            let launchState = AppRuntimeState.beginLaunchIfNeeded()
            if launchState.wasUnexpectedTermination {
                AppRuntimeState.recordBreadcrumb("unexpected-termination-detected")
            }
            CacheJanitor.prepareForLaunch()
        }

        let globalPreferences = GlobalPreferences(defaults: defaults, readLoginItem: !launch.isIsolated)
        let claude = ClaudeUsageViewModel(secureStore: secureStore, defaults: defaults)
        // Codex's "Get usage by terminal" route: a runner that never runs anything while isolated.
        let codexTerminalRunner: any CodexTerminalRunning = launch.isIsolated
            ? NullCodexTerminalRunner()
            : UserUnixTaskCodexTerminalRunner()
        let codex = CodexUsageViewModel(secureStore: secureStore, defaults: defaults, terminalRunner: codexTerminalRunner)
        let grok = GrokUsageViewModel(secureStore: secureStore, defaults: defaults)
        let openRouter = OpenRouterBudgetViewModel(secureStore: secureStore, defaults: defaults)
        let claudeAPI = ClaudePlatformViewModel(secureStore: secureStore, defaults: defaults)
        let openCode = OpenCodeViewModel(secureStore: secureStore, defaults: defaults)
        // Isolated (test host, UI tests): a runner that never runs anything on this Mac.
        let googleAIRunner: any GoogleAIScriptRunning = launch.isIsolated
            ? NullGoogleAIScriptRunner()
            : UserUnixTaskGoogleAIRunner()
        let googleAI = GoogleAIViewModel(defaults: defaults, runner: googleAIRunner)
        let miniMax = MiniMaxViewModel(secureStore: secureStore, defaults: defaults)
        // Isolated: the same — a runner that never runs the user's `bl`.
        let alibabaRunner: any AlibabaScriptRunning = launch.isIsolated
            ? NullAlibabaScriptRunner()
            : UserUnixTaskAlibabaRunner()
        let alibaba = AlibabaViewModel(defaults: defaults, runner: alibabaRunner)
        let enabled = EnabledProviders(defaults: groupDefaults)
        let coordinator = ProviderRuntimeCoordinator(
            claude: claude,
            codex: codex,
            grok: grok,
            openRouter: openRouter,
            claudeAPI: claudeAPI,
            openCode: openCode,
            googleAI: googleAI,
            miniMax: miniMax,
            alibaba: alibaba
        )
        // The Service (plan: Service): HTTP + MCP over what the view models already hold. Only the
        // MCP `refresh` tool starts a fetch, through the coordinator.
        // Isolated (test host, UI tests) it never listens.
        let collector = ServiceReportCollector(
            providers: enabled, claude: claude, codex: codex, grok: grok, openRouter: openRouter,
            claudeAPI: claudeAPI, openCode: openCode, googleAI: googleAI, miniMax: miniMax, alibaba: alibaba
        )
        let servicePreferences = ServicePreferences(defaults: defaults)
        let service = ServiceController(
            preferences: servicePreferences,
            tokenStore: ServiceTokenStore(secureStore: secureStore),
            appVersion: Bundle.main.comboAppVersion,
            canListen: !launch.isIsolated,
            refresh: ServiceRefresher(coordinator: coordinator, dataset: { collector.dataset() }).action,
            data: collector.source
        )
        let reviewer = ReviewerMode(
            providers: enabled,
            runtimes: [
                .claude: claude, .codex: codex, .grok: grok, .openrouter: openRouter, .claudeapi: claudeAPI,
                .opencode: openCode, .googleai: googleAI, .minimax: miniMax, .alibaba: alibaba
            ]
        )

        globalPreferences.onChange = { change in
            switch change {
            case .pollingInterval(let minutes):
                claude.pollingIntervalMinutes = minutes
                codex.pollingIntervalMinutes = minutes
                grok.pollingIntervalMinutes = minutes
                openRouter.pollingIntervalMinutes = minutes
                claudeAPI.pollingIntervalMinutes = minutes
                openCode.pollingIntervalMinutes = minutes
                googleAI.pollingIntervalMinutes = minutes
                miniMax.pollingIntervalMinutes = minutes
                alibaba.pollingIntervalMinutes = minutes
            case .percentageMode(let showRemaining):
                // The money providers sit this out: their indicators read each in its own sense
                // (credit as remaining, spend as used), so one global switch would misreport.
                // OpenCode's Go percentages and MiniMax's follow it too, read straight from
                // `globalPreferences` in their label closures below; OpenCode's money never does.
                claude.showRemainingPercent = showRemaining
                codex.showRemainingPercent = showRemaining
                grok.showRemainingPercent = showRemaining
            case .language:
                break
            }
        }
        globalPreferences.publishCurrentValues()

        _viewModel = State(initialValue: claude)
        _codexViewModel = State(initialValue: codex)
        _grokViewModel = State(initialValue: grok)
        _openRouterViewModel = State(initialValue: openRouter)
        _claudeAPIViewModel = State(initialValue: claudeAPI)
        _openCodeViewModel = State(initialValue: openCode)
        _googleAIViewModel = State(initialValue: googleAI)
        _miniMaxViewModel = State(initialValue: miniMax)
        _alibabaViewModel = State(initialValue: alibaba)
        _enabledProviders = State(initialValue: enabled)
        _preferences = State(initialValue: globalPreferences)
        _service = State(initialValue: service)

        // Auxiliary windows, hosted by AppKit on demand.
        let router = WindowRouter.shared
        router.register(.loginClaude) {
            AnyView(ClaudeLoginView { sessionKey in
                Task { await claude.handleLoginSuccess(sessionKey: sessionKey) }
            })
        }
        router.register(.loginCodex) {
            AnyView(CodexLoginView { cookies in
                await codex.handleLoginSuccess(sessionCookies: cookies)
            })
        }
        router.register(.loginGrok) {
            AnyView(GrokLoginView(viewModel: grok))
        }
        router.register(.connectOpenRouter) {
            AnyView(OpenRouterConnectKeyView(viewModel: openRouter))
        }
        router.register(.loginClaudeAPI) {
            AnyView(ClaudePlatformLoginView { cookies in
                await claudeAPI.handleLoginSuccess(sessionCookies: cookies)
            })
        }
        router.register(.connectOpenCode) {
            AnyView(OpenCodeConnectKeyView(viewModel: openCode))
        }
        router.register(.setupGoogleAI) {
            AnyView(GoogleAISetupView(viewModel: googleAI))
        }
        router.register(.connectMiniMax) {
            AnyView(MiniMaxConnectKeyView(viewModel: miniMax))
        }
        router.register(.setupCodexTerminal) {
            AnyView(CodexTerminalSetupView(viewModel: codex))
        }
        router.register(.setupAlibaba) {
            AnyView(AlibabaSetupView(viewModel: alibaba))
        }

        // The grouped dropdown's view of each provider, from the same view models: its compact
        // section, its own Refresh, and — for the money providers — its balance lines. In
        // `ProviderID` order, which is the order the sections appear in.
        let groupedEntries: [GroupedMenuEntry] = [
            GroupedMenuEntry(
                id: .claude,
                section: { AnyView(ClaudeGroupedSection(viewModel: claude)) },
                refresh: { await claude.refreshUsage() },
                isRefreshing: { claude.isLoading },
                nextRefreshAt: { claude.nextRefreshAt },
                canRefresh: { claude.authState.isAuthenticated && !claude.isDemoMode },
                isDemo: { claude.isDemoMode },
                balances: { [] }
            ),
            GroupedMenuEntry(
                id: .codex,
                section: { AnyView(CodexGroupedSection(viewModel: codex)) },
                refresh: { await codex.refreshUsage() },
                isRefreshing: { codex.isLoading },
                nextRefreshAt: { codex.nextRefreshAt },
                canRefresh: { codex.isConnected && !codex.isDemoMode },
                isDemo: { codex.isDemoMode },
                balances: { [] }
            ),
            GroupedMenuEntry(
                id: .grok,
                section: { AnyView(GrokGroupedSection(viewModel: grok)) },
                refresh: { await grok.refreshUsage() },
                isRefreshing: { grok.isLoading },
                nextRefreshAt: { grok.nextRefreshAt },
                canRefresh: { grok.authState.showsUsage && !grok.isDemoMode },
                isDemo: { grok.isDemoMode },
                balances: { [] }
            ),
            GroupedMenuEntry(
                id: .openrouter,
                section: nil,
                refresh: { await openRouter.refresh() },
                isRefreshing: { openRouter.isLoading },
                nextRefreshAt: { openRouter.nextRefreshAt },
                canRefresh: { openRouter.connectionState.showsBudgets && !openRouter.isDemoMode },
                isDemo: { openRouter.isDemoMode },
                balances: {
                    OpenRouterGroupedBalance.lines(
                        snapshot: openRouter.snapshot,
                        connectionState: openRouter.connectionState,
                        style: openRouter.currencyStyle
                    )
                }
            ),
            GroupedMenuEntry(
                id: .claudeapi,
                section: nil,
                refresh: { await claudeAPI.refreshUsage() },
                isRefreshing: { claudeAPI.isLoading },
                nextRefreshAt: { claudeAPI.nextRefreshAt },
                canRefresh: { claudeAPI.authState.isAuthenticated && !claudeAPI.isDemoMode },
                isDemo: { claudeAPI.isDemoMode },
                balances: {
                    ClaudePlatformGroupedBalance.lines(
                        snapshot: claudeAPI.snapshot,
                        isSignedIn: claudeAPI.authState.isAuthenticated,
                        style: claudeAPI.currencyStyle
                    )
                }
            ),
            GroupedMenuEntry(
                id: .opencode,
                section: { AnyView(OpenCodeGroupedSection(viewModel: openCode)) },
                refresh: { await openCode.refreshUsage() },
                isRefreshing: { openCode.isLoading },
                nextRefreshAt: { openCode.nextRefreshAt },
                canRefresh: {
                    guard case .connected = openCode.connectionState else { return false }
                    return !openCode.isDemoMode
                },
                isDemo: { openCode.isDemoMode },
                balances: {
                    OpenCodeGroupedBalance.lines(
                        snapshot: openCode.snapshot,
                        connectionState: openCode.connectionState,
                        style: openCode.currencyStyle
                    )
                }
            ),
            GroupedMenuEntry(
                id: .googleai,
                section: { AnyView(GoogleAIGroupedSection(viewModel: googleAI)) },
                refresh: { await googleAI.refreshUsage() },
                isRefreshing: { googleAI.isLoading },
                nextRefreshAt: { googleAI.nextRefreshAt },
                canRefresh: { !googleAI.needsSetup && !googleAI.isDemoMode },
                isDemo: { googleAI.isDemoMode },
                balances: { [] }
            ),
            GroupedMenuEntry(
                id: .minimax,
                section: { AnyView(MiniMaxGroupedSection(viewModel: miniMax)) },
                refresh: { await miniMax.refreshUsage() },
                isRefreshing: { miniMax.isLoading },
                nextRefreshAt: { miniMax.nextRefreshAt },
                canRefresh: {
                    guard case .connected = miniMax.connectionState else { return false }
                    return !miniMax.isDemoMode
                },
                isDemo: { miniMax.isDemoMode },
                balances: { [] }
            ),
            GroupedMenuEntry(
                id: .alibaba,
                section: { AnyView(AlibabaGroupedSection(viewModel: alibaba)) },
                refresh: { await alibaba.refreshUsage() },
                isRefreshing: { alibaba.isLoading },
                nextRefreshAt: { alibaba.nextRefreshAt },
                canRefresh: { !alibaba.needsSetup && !alibaba.isDemoMode },
                isDemo: { alibaba.isDemoMode },
                balances: { [] }
            )
        ]

        // Menu-bar items: one per enabled provider, label from the provider, dropdown is the
        // provider's SwiftUI view in a popover — or, when grouping is on and two or more
        // providers are enabled, one plain item for all of them.
        let statusItems = StatusItemController(
            providers: [
                .init(
                    id: .claude,
                    label: {
                        ClaudeMenuBarLabel.make(
                            usageData: claude.usageData,
                            authState: claude.authState,
                            showRemainingPercent: globalPreferences.showRemainingPercent,
                            usageDisplay: claude.menuBarText.usageDisplay,
                            ringSource: claude.menuBarText.ringSource,
                            ringSense: claude.menuBarText.ringSense,
                            font: claude.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(ClaudeMenuBarView(
                            viewModel: claude,
                            providers: enabled,
                            preferences: globalPreferences,
                            reviewerMode: reviewer
                        ))
                    }
                ),
                .init(
                    id: .codex,
                    label: {
                        CodexMenuBarLabel.make(
                            usageData: codex.usageData,
                            isConnected: codex.isConnected,
                            showRemainingPercent: globalPreferences.showRemainingPercent,
                            usageDisplay: codex.menuBarText.usageDisplay,
                            ringSource: codex.menuBarText.ringSource,
                            ringSense: codex.menuBarText.ringSense,
                            font: codex.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(CodexMenuBarView(viewModel: codex, providers: enabled, preferences: globalPreferences))
                    }
                ),
                .init(
                    id: .grok,
                    label: {
                        GrokMenuBarLabel.make(
                            usageData: grok.usageData,
                            authState: grok.authState,
                            showRemainingPercent: globalPreferences.showRemainingPercent,
                            usageDisplay: grok.menuBarText.usageDisplay,
                            ringSource: grok.menuBarText.ringSource,
                            ringSense: grok.menuBarText.ringSense,
                            font: grok.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(GrokMenuBarView(viewModel: grok, providers: enabled, preferences: globalPreferences))
                    }
                ),
                .init(
                    id: .openrouter,
                    label: {
                        OpenRouterMenuBarLabel.make(
                            snapshot: openRouter.snapshot,
                            connectionState: openRouter.connectionState,
                            display: openRouter.menuBarDisplay,
                            currencyStyle: openRouter.currencyStyle,
                            ringFill: openRouter.ringFill,
                            font: openRouter.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(OpenRouterMenuBarView(viewModel: openRouter, providers: enabled, preferences: globalPreferences))
                    }
                ),
                .init(
                    id: .claudeapi,
                    label: {
                        ClaudePlatformMenuBarLabel.make(
                            snapshot: claudeAPI.snapshot,
                            authState: claudeAPI.authState,
                            display: claudeAPI.menuBarDisplay,
                            currencyStyle: claudeAPI.currencyStyle,
                            ringFill: claudeAPI.ringFill,
                            font: claudeAPI.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(ClaudePlatformMenuBarView(viewModel: claudeAPI, providers: enabled, preferences: globalPreferences))
                    }
                ),
                .init(
                    id: .opencode,
                    label: {
                        OpenCodeMenuBarLabel.make(
                            snapshot: openCode.snapshot,
                            connectionState: openCode.connectionState,
                            display: openCode.menuBarDisplay,
                            showRemainingPercent: globalPreferences.showRemainingPercent,
                            currencyStyle: openCode.currencyStyle,
                            ringFill: openCode.ringFill,
                            font: openCode.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(OpenCodeMenuBarView(viewModel: openCode, providers: enabled, preferences: globalPreferences))
                    }
                ),
                .init(
                    id: .googleai,
                    label: {
                        // Its percentage follows the global remaining/used switch, read here as
                        // OpenCode's Go figures are.
                        GoogleAIMenuBarLabel.make(
                            usage: googleAI.usage,
                            showsUsage: googleAI.showsUsage,
                            showRemainingPercent: globalPreferences.showRemainingPercent,
                            font: googleAI.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(GoogleAIMenuBarView(viewModel: googleAI, providers: enabled, preferences: globalPreferences))
                    }
                ),
                .init(
                    id: .minimax,
                    label: {
                        MiniMaxMenuBarLabel.make(
                            snapshot: miniMax.snapshot,
                            connectionState: miniMax.connectionState,
                            display: miniMax.menuBarDisplay,
                            showRemainingPercent: globalPreferences.showRemainingPercent,
                            ringFill: miniMax.ringFill,
                            font: miniMax.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(MiniMaxMenuBarView(viewModel: miniMax, providers: enabled, preferences: globalPreferences))
                    }
                ),
                .init(
                    id: .alibaba,
                    label: {
                        // Its percentage follows the global remaining/used switch, as Google AI's does.
                        AlibabaMenuBarLabel.make(
                            usage: alibaba.usage,
                            showsUsage: alibaba.showsUsage,
                            showRemainingPercent: globalPreferences.showRemainingPercent,
                            font: alibaba.menuBarText.font
                        )
                    },
                    content: {
                        AnyView(AlibabaMenuBarView(viewModel: alibaba, providers: enabled, preferences: globalPreferences))
                    }
                )
            ],
            enabledProviders: enabled,
            grouped: .init(
                isOn: {
                    GroupedMenuRule.isEffective(
                        preference: globalPreferences.groupMenuBarItems,
                        enabledCount: enabled.values.count
                    )
                },
                content: {
                    AnyView(GroupedMenuBarView(entries: groupedEntries, providers: enabled, preferences: globalPreferences))
                }
            )
        )
        _statusItems = State(initialValue: statusItems)

        // The delegate owns lifecycle: it shows the status items and starts the coordinator
        // once the app has finished launching, and stops everything on termination.
        AppServices.shared = AppServices(
            coordinator: coordinator,
            providers: enabled,
            reviewerMode: reviewer,
            statusItems: statusItems,
            preferences: globalPreferences,
            service: service,
            launch: launch
        )

        if !launch.isIsolated {
            AppRuntimeState.recordBreadcrumb("app-init")
        }
    }

    private static func terminateIfSecondaryInstance() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return }
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        if runningApps.count > 1 {
            // Terminate after a brief delay to ensure NSApp is ready
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    var body: some Scene {
        Settings {
            SettingsView(
                viewModel: viewModel,
                codexViewModel: codexViewModel,
                grokViewModel: grokViewModel,
                openRouterViewModel: openRouterViewModel,
                claudeAPIViewModel: claudeAPIViewModel,
                openCodeViewModel: openCodeViewModel,
                googleAIViewModel: googleAIViewModel,
                miniMaxViewModel: miniMaxViewModel,
                alibabaViewModel: alibabaViewModel,
                providers: enabledProviders,
                preferences: preferences,
                service: service,
                resetMenuBarPositions: { statusItems.resetPositions() }
            )
        }
        .windowResizability(.contentMinSize)
    }
}

enum AppMemoryPressureLevel: String, Sendable {
    case warning
    case critical
}

extension Notification.Name {
    static let planTrackerMemoryPressure = Notification.Name("PlanTrackerMemoryPressure")
}

struct LaunchRecoveryState: Sendable {
    let wasUnexpectedTermination: Bool
    let previousLaunchDate: Date?
    let previousHeartbeatDate: Date?
}

/// Launch bookkeeping and bounded lifecycle breadcrumbs. Host-level only: providers add
/// their own id to the messages they record and never log data values.
enum AppRuntimeState {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.infinitecontext.plantracker",
        category: "Lifecycle"
    )
    private static let defaults = UserDefaults.standard
    private static let didLaunchCleanlyKey = "host.runtime.didLaunchCleanly"
    private static let lastLaunchDateKey = "host.runtime.lastLaunchDate"
    private static let lastLaunchTimestampKey = "host.runtime.lastLaunchTimestamp"
    private static let lastHeartbeatDateKey = "host.runtime.lastHeartbeatDate"
    private static let lastHeartbeatTimestampKey = "host.runtime.lastHeartbeatTimestamp"
    private static let lastBreadcrumbsKey = "host.runtime.lastBreadcrumbs"
    private static let maxBreadcrumbs = 40
    private static var cachedLaunchState: LaunchRecoveryState?
    /// Breadcrumbs are quiet while isolated (tests, UI tests) so they never touch real defaults.
    static var isSilenced = AppLaunchContext.current.isIsolated

    static func beginLaunchIfNeeded() -> LaunchRecoveryState {
        if let cachedLaunchState {
            return cachedLaunchState
        }

        let previousLaunchDate = defaults.object(forKey: lastLaunchDateKey) as? Date
        let previousHeartbeatDate = defaults.object(forKey: lastHeartbeatDateKey) as? Date
        let hadPriorLaunch = previousLaunchDate != nil
        let didLaunchCleanly = defaults.object(forKey: didLaunchCleanlyKey) as? Bool ?? true

        let state = LaunchRecoveryState(
            wasUnexpectedTermination: hadPriorLaunch && !didLaunchCleanly,
            previousLaunchDate: previousLaunchDate,
            previousHeartbeatDate: previousHeartbeatDate
        )

        let now = Date()
        defaults.set(false, forKey: didLaunchCleanlyKey)
        defaults.set(now, forKey: lastLaunchDateKey)
        defaults.set(now.timeIntervalSince1970, forKey: lastLaunchTimestampKey)
        defaults.set(now, forKey: lastHeartbeatDateKey)
        defaults.set(now.timeIntervalSince1970, forKey: lastHeartbeatTimestampKey)
        LoginItemSharedState.markMainAppLaunch(at: now)
        cachedLaunchState = state

        recordBreadcrumb("launch-begin")
        return state
    }

    static func recordHeartbeat(reason: String) {
        guard !isSilenced else { return }
        let now = Date()
        defaults.set(now, forKey: lastHeartbeatDateKey)
        defaults.set(now.timeIntervalSince1970, forKey: lastHeartbeatTimestampKey)
        LoginItemSharedState.markHeartbeat(at: now)
        recordBreadcrumb("heartbeat-\(reason)")
    }

    static func recordBreadcrumb(_ message: String) {
        guard !isSilenced else { return }
        let formatter = ISO8601DateFormatter()
        let entry = "\(formatter.string(from: Date())) \(message)"
        logger.notice("\(entry, privacy: .public)")

        var breadcrumbs = defaults.stringArray(forKey: lastBreadcrumbsKey) ?? []
        breadcrumbs.append(entry)
        if breadcrumbs.count > maxBreadcrumbs {
            breadcrumbs.removeFirst(breadcrumbs.count - maxBreadcrumbs)
        }
        defaults.set(breadcrumbs, forKey: lastBreadcrumbsKey)
        let now = Date()
        defaults.set(now, forKey: lastHeartbeatDateKey)
        defaults.set(now.timeIntervalSince1970, forKey: lastHeartbeatTimestampKey)
        LoginItemSharedState.markHeartbeat(at: now)
    }

    /// Called exactly once per process, from the delegate, after runtimes have stopped.
    static func markCleanTermination() {
        guard !isSilenced, isPrimaryInstance else { return }
        defaults.set(true, forKey: didLaunchCleanlyKey)
        let now = Date()
        defaults.set(now, forKey: lastHeartbeatDateKey)
        defaults.set(now.timeIntervalSince1970, forKey: lastHeartbeatTimestampKey)
        LoginItemSharedState.markCleanTermination(at: now)
        recordBreadcrumb("termination-clean")
        defaults.synchronize()
    }

    /// Records intent before Quit so the login helper does not relaunch the app.
    static func prepareForUserInitiatedTermination(reason: String) {
        guard !isSilenced, isPrimaryInstance else { return }
        let now = Date()
        LoginItemSharedState.markUserInitiatedTermination(at: now)
        recordBreadcrumb("termination-user-\(reason)")
        defaults.synchronize()
    }

    private static var isPrimaryInstance: Bool {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return true }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).count <= 1
    }
}

/// Everything the app delegate needs from the composition root. Set once in `App.init`,
/// before the delegate's launch callback runs.
@MainActor
final class AppServices {
    static var shared: AppServices?

    let coordinator: ProviderRuntimeCoordinator
    let providers: EnabledProviders
    let reviewerMode: ReviewerMode
    let statusItems: StatusItemController
    let preferences: GlobalPreferences
    let service: ServiceController
    let launch: AppLaunchContext

    init(
        coordinator: ProviderRuntimeCoordinator,
        providers: EnabledProviders,
        reviewerMode: ReviewerMode,
        statusItems: StatusItemController,
        preferences: GlobalPreferences,
        service: ServiceController,
        launch: AppLaunchContext
    ) {
        self.coordinator = coordinator
        self.providers = providers
        self.reviewerMode = reviewerMode
        self.statusItems = statusItems
        self.preferences = preferences
        self.service = service
        self.launch = launch
    }
}

final class PlanTrackerAppDelegate: NSObject, NSApplicationDelegate {
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppRuntimeState.recordBreadcrumb("did-finish-launching")
        installMemoryPressureSource()

        guard let services = AppServices.shared else { return }
        // The unit-test host only needs to exist; it must not start providers or show items.
        guard !services.launch.isTestHost else { return }

        services.statusItems.start()
        // Before the demo return, so demo mode serves its demo figures; the test host never
        // gets here, and the controller is inert while isolated anyway.
        services.service.start()

        if services.launch.isDemo {
            services.reviewerMode.activate()
            return
        }
        services.coordinator.start(observing: services.providers)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppRuntimeState.recordBreadcrumb("did-become-active")
        guard let services = AppServices.shared, !services.launch.isTestHost else { return }
        // The user may have just flipped the Login Items switch in System Settings.
        services.preferences.refreshLoginItemState()
    }

    /// Opening the app again — Finder, Dock, `open -a` — while it is running. The user asked for
    /// the app, so Settings comes up: the one way in that works even if macOS hides the items.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let services = AppServices.shared, !services.launch.isTestHost else { return true }
        WindowRouter.shared.openSettings()
        return true
    }

    func applicationDidResignActive(_ notification: Notification) {
        AppRuntimeState.recordBreadcrumb("did-resign-active")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        isTerminating = true
        guard let services = AppServices.shared else { return .terminateNow }
        services.statusItems.closeAll()
        // Cancels both listeners and every open connection before anything else stops.
        services.service.stop()
        Task { @MainActor in
            await services.coordinator.stopAll()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppRuntimeState.markCleanTermination()
    }

    private func installMemoryPressureSource() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.handleMemoryPressureEvent(source.data)
        }
        source.resume()
        memoryPressureSource = source
        AppRuntimeState.recordBreadcrumb("memory-pressure-monitor-installed")
    }

    private func handleMemoryPressureEvent(_ event: DispatchSource.MemoryPressureEvent) {
        let level: AppMemoryPressureLevel
        if event.contains(.critical) {
            level = .critical
        } else if event.contains(.warning) {
            level = .warning
        } else {
            return
        }

        AppRuntimeState.recordBreadcrumb("memory-pressure-\(level.rawValue)")
        NotificationCenter.default.post(name: .planTrackerMemoryPressure, object: level)
    }
}

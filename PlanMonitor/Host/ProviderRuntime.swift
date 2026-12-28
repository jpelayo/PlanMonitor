import Foundation

/// What a manual Refresh through a helper script brought. The scripts answer with their previous
/// run's figures, so a refresh that "worked" may still have brought old ones.
nonisolated enum ManualRefreshOutcome: Sendable, Equatable {
    /// New figures, or ones the script cannot date: the view model's update time is `from` or later.
    case new(from: Date)
    /// The program was slower than every retry; the new figures come with a later run.
    case old
    case failed
}

@MainActor
protocol ProviderRuntime: AnyObject {
    var providerID: ProviderID { get }
    /// A manual Refresh is running.
    var isLoading: Bool { get }
    var isDemoMode: Bool { get }
    /// The last manual Refresh's outcome, for providers read through a script; `nil` for the others.
    var refreshOutcome: ManualRefreshOutcome? { get }
    func enable() async
    func disable() async
    func refresh() async
    func handleMemoryPressure(_ level: AppMemoryPressureLevel) async
}

extension ProviderRuntime {
    var refreshOutcome: ManualRefreshOutcome? { nil }

    /// Providers without transient caches have nothing to do under pressure.
    func handleMemoryPressure(_ level: AppMemoryPressureLevel) async {}
}

extension ClaudeUsageViewModel: ProviderRuntime {
    var providerID: ProviderID { .claude }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

extension CodexUsageViewModel: ProviderRuntime {
    var providerID: ProviderID { .codex }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

extension GrokUsageViewModel: ProviderRuntime {
    var providerID: ProviderID { .grok }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

extension OpenRouterBudgetViewModel: ProviderRuntime {
    var providerID: ProviderID { .openrouter }
    func enable() async { await resume() }
    func disable() async { await suspend() }
}

extension ClaudePlatformViewModel: ProviderRuntime {
    var providerID: ProviderID { .claudeapi }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

extension OpenCodeViewModel: ProviderRuntime {
    var providerID: ProviderID { .opencode }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

extension GoogleAIViewModel: ProviderRuntime {
    var providerID: ProviderID { .googleai }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

extension MiniMaxViewModel: ProviderRuntime {
    var providerID: ProviderID { .minimax }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

extension AlibabaViewModel: ProviderRuntime {
    var providerID: ProviderID { .alibaba }
    func enable() async { await resume() }
    func disable() async { await suspend() }
    func refresh() async { await refreshUsage() }
}

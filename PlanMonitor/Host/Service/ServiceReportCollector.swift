import Foundation

/// Gathers the enabled providers' exports on the main actor, in `ProviderID` order (OpenCode's two
/// entries in its place: `opencodego`, then `opencode`). Built by the
/// composition root; the listener reaches it only through `ServiceDataSource`, one call per request.
final class ServiceReportCollector {
    private let providers: EnabledProviders
    private let claude: ClaudeUsageViewModel
    private let codex: CodexUsageViewModel
    private let grok: GrokUsageViewModel
    private let openRouter: OpenRouterBudgetViewModel
    private let claudeAPI: ClaudePlatformViewModel
    private let openCode: OpenCodeViewModel
    private let googleAI: GoogleAIViewModel
    private let miniMax: MiniMaxViewModel
    private let alibaba: AlibabaViewModel

    init(
        providers: EnabledProviders,
        claude: ClaudeUsageViewModel,
        codex: CodexUsageViewModel,
        grok: GrokUsageViewModel,
        openRouter: OpenRouterBudgetViewModel,
        claudeAPI: ClaudePlatformViewModel,
        openCode: OpenCodeViewModel,
        googleAI: GoogleAIViewModel,
        miniMax: MiniMaxViewModel,
        alibaba: AlibabaViewModel
    ) {
        self.providers = providers
        self.claude = claude
        self.codex = codex
        self.grok = grok
        self.openRouter = openRouter
        self.claudeAPI = claudeAPI
        self.openCode = openCode
        self.googleAI = googleAI
        self.miniMax = miniMax
        self.alibaba = alibaba
    }

    func dataset(now: Date = Date()) -> ServiceDataset {
        let reports = ProviderID.allCases.filter(providers.isEnabled).flatMap(reports)
        return ServiceDataset(reports: reports, known: ProviderID.allServiceIDs, now: now)
    }

    /// One report per provider, under its own id — except OpenCode, served as `opencodego` (the Go
    /// limits) and `opencode` (the credit).
    private func reports(_ provider: ProviderID) -> [ServiceProviderReport] {
        let id = provider.rawValue
        switch provider {
        case .claude: return [claude.serviceReport(id: id)]
        case .codex: return [codex.serviceReport(id: id)]
        case .grok: return [grok.serviceReport(id: id)]
        case .openrouter: return [openRouter.serviceReport(id: id)]
        case .claudeapi: return [claudeAPI.serviceReport(id: id)]
        case .opencode: return openCode.serviceReports()
        case .googleai: return [googleAI.serviceReport(id: id)]
        case .minimax: return [miniMax.serviceReport(id: id)]
        case .alibaba: return [alibaba.serviceReport(id: id)]
        }
    }

    /// The source the listeners call: hops to the main actor, reads, hops back.
    var source: ServiceDataSource {
        { [self] in await MainActor.run { self.dataset() } }
    }
}

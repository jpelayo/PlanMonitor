import Foundation

nonisolated enum ProviderID: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude
    case codex
    case grok
    case openrouter
    /// Providers added later are declared last, newest at the end, on purpose: status items are
    /// created from `allCases.reversed()` with AppKit inserting at the left edge, so the last case
    /// lands rightmost — and existing users' items keep their order.
    case claudeapi
    case opencode
    /// Google AI: the Antigravity limits, read by running `agy` through a user-installed script.
    case googleai
    /// MiniMax: the Token Plan's 5-hour and weekly windows, read with a pasted Token Plan key.
    case minimax
    /// Alibaba: the Model Studio Token Plan, read by running the user's own `bl` through a
    /// user-installed script, as Google AI runs `agy`.
    case alibaba

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .grok: "Grok"
        case .openrouter: "OpenRouter"
        case .claudeapi: "Claude-API"
        case .opencode: "OpenCode"
        case .googleai: "Google AI"
        case .minimax: "MiniMax"
        case .alibaba: "Alibaba"
        }
    }
}

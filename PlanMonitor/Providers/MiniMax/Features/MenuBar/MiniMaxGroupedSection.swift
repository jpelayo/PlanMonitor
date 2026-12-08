import SwiftUI

/// MiniMax's section of the grouped dropdown: every bar its dropdown draws, one line each. Reads
/// only MiniMax's own view model. No balance: a key reads no credit.
struct MiniMaxGroupedSection: View {
    @Bindable var viewModel: MiniMaxViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch viewModel.connectionState {
            case .connected:
                GroupedSectionHeader(
                    title: ProviderID.minimax.displayName,
                    staleSince: viewModel.isStale ? viewModel.lastUpdated : nil,
                    isDemo: viewModel.isDemoMode
                )
                rows
            case .invalidKey(_, let reason):
                // A refused key: no figures, the reason and the way out.
                GroupedSectionHeader(
                    title: ProviderID.minimax.displayName,
                    actionTitle: String(localized: "Replace key"),
                    action: { WindowRouter.shared.open(.connectMiniMax) }
                )
                if !reason.isEmpty {
                    GroupedSectionNote(text: reason, tint: .red)
                }
            case .validating:
                GroupedSectionHeader(title: ProviderID.minimax.displayName)
                ProgressView().controlSize(.small)
            case .disconnected:
                GroupedSectionHeader(
                    title: ProviderID.minimax.displayName,
                    actionTitle: String(localized: "Connect"),
                    action: { WindowRouter.shared.open(.connectMiniMax) }
                )
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        if let usage = viewModel.snapshot.usage {
            // The same bars as `MiniMaxMenuBarView.usageSection`: the 5-hour plain, the weekly with
            // seven segments, both with the pace marker.
            ForEach(usage.models) { model in
                let suffix = usage.models.count > 1 ? " · \(model.name)" : ""
                if let window = model.fiveHour {
                    windowRow(String(localized: "5-hour limit") + suffix, window, duration: MiniMaxUsage.fiveHourDuration)
                }
                if let window = model.weekly {
                    windowRow(String(localized: "Weekly limit") + suffix, window, segments: 7, duration: MiniMaxUsage.weeklyDuration)
                }
            }
            if let error = viewModel.errorMessage {
                GroupedSectionNote(text: error, tint: .red)
            }
        } else if viewModel.isLoading {
            ProgressView().controlSize(.small)
        } else if let error = viewModel.errorMessage {
            GroupedSectionNote(text: error, tint: .red)
        } else {
            GroupedSectionNote(text: String(localized: "No usage data yet"))
        }
    }

    private func windowRow(
        _ title: String,
        _ window: MiniMaxWindow,
        segments: Int? = nil,
        duration: TimeInterval
    ) -> some View {
        let used = window.effectivePercent / 100
        return CompactGaugeRow(
            title: title,
            fraction: used,
            color: MiniMaxSeverity(used).color,
            resetsAt: window.resetsAt,
            segments: segments ?? 1,
            marker: UsageWindowKind.elapsedFraction(resetsAt: window.resetsAt, duration: duration)
        )
    }
}

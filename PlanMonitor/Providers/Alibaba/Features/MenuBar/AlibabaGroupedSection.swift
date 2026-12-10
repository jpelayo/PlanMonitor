import SwiftUI

/// Alibaba's section of the grouped dropdown: every bar its own dropdown draws, one line each, with
/// the same segments and pace marker. Reads only its own view model. No balance: credits are not
/// money.
struct AlibabaGroupedSection: View {
    @Bindable var viewModel: AlibabaViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if viewModel.needsSetup {
                GroupedSectionHeader(
                    title: ProviderID.alibaba.displayName,
                    actionTitle: String(localized: "Set up…"),
                    action: { WindowRouter.shared.open(.setupAlibaba) }
                )
                if let problem = viewModel.setupProblem {
                    GroupedSectionNote(text: problem, tint: .red)
                }
            } else {
                GroupedSectionHeader(
                    title: ProviderID.alibaba.displayName,
                    staleSince: viewModel.isStale ? viewModel.lastUpdated : nil,
                    isDemo: viewModel.isDemoMode
                )
                rows
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        if viewModel.usage.isEmpty {
            if viewModel.isLoading {
                ProgressView().controlSize(.small)
            } else if let error = viewModel.errorMessage {
                GroupedSectionNote(text: error, tint: .red)
            } else {
                GroupedSectionNote(text: String(localized: "No usage data yet"))
            }
        } else {
            if let zoom = viewModel.virtualWeek {
                // The month, zoomed: the month's figure, the zoomed bar, no reset of its own.
                CompactGaugeRow(
                    title: String(localized: "Virtual weekly limit"),
                    fraction: zoom.monthPercent / 100,
                    color: AlibabaSeverity(zoom.monthPercent / 100).color,
                    segments: zoom.days,
                    marker: zoom.marker,
                    barFraction: zoom.fill
                )
            }
            ForEach(viewModel.usage.windows) { window in
                let used = window.effectivePercent / 100
                CompactGaugeRow(
                    title: window.title,
                    fraction: used,
                    color: AlibabaSeverity(used).color,
                    resetsAt: window.resetsAt,
                    segments: window.segments ?? 1,
                    marker: UsageWindowKind.elapsedFraction(resetsAt: window.resetsAt, duration: window.duration),
                    monthly: window.isMonthly
                )
            }
            if let error = viewModel.errorMessage {
                GroupedSectionNote(text: error, tint: .red)
            }
        }
    }
}

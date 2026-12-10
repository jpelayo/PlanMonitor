import SwiftUI

/// The Alibaba dropdown. House geometry (320pt, 16pt insets) and header order: title, source line
/// with the demo marker, the session time line. Then one card per Token Plan window, shortest
/// first. No status pill and no log-out row: bl keeps its own sign-in.
struct AlibabaMenuBarView: View {
    @Bindable var viewModel: AlibabaViewModel
    @Bindable var providers: EnabledProviders
    @Bindable var preferences: GlobalPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if viewModel.needsSetup {
                setupContent
            } else {
                usageContent
            }
        }
        .frame(width: 320)
        .padding(.bottom, 10)
    }

    // MARK: - Usage

    @ViewBuilder
    private var usageContent: some View {
        header
            .padding()

        Divider()

        VStack(alignment: .leading, spacing: 12) {
            if viewModel.usage.isEmpty {
                if viewModel.isLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else {
                    Text(String(localized: "No usage data yet"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            } else {
                if let zoom = viewModel.virtualWeek {
                    AlibabaVirtualWeekCard(zoom: zoom)
                }
                ForEach(viewModel.usage.windows) { window in
                    AlibabaWindowCard(window: window)
                }
            }
        }
        .padding()

        statusRows

        Divider()

        SharedMenuFooter(
            providers: providers,
            preferences: preferences,
            isRefreshing: viewModel.isLoading,
            nextRefreshAt: viewModel.nextRefreshAt,
            refreshAction: { await viewModel.refreshUsage() },
            refreshEnabled: !viewModel.isDemoMode
        )
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "PlanMonitor for Alibaba"))
                .font(.headline)
            HStack(spacing: 4) {
                Text(String(localized: "Token Plan, read with bl"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if viewModel.isDemoMode {
                    Text(verbatim: "• \(String(localized: "Demo"))")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            SessionTimeLine(text: viewModel.dailySessionFormatted) {
                EmptyView()
            }
        }
    }

    // MARK: - Status rows

    @ViewBuilder
    private var statusRows: some View {
        if let error = viewModel.errorMessage {
            statusText(error, tint: .red)
        }
        if let updated = viewModel.lastUpdated, viewModel.isStale {
            statusText(String(localized: "Stale — last updated \(relative(updated))"), tint: .secondary)
        }
    }

    private func statusText(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
    }

    // MARK: - Setup

    @ViewBuilder
    private var setupContent: some View {
        VStack(spacing: 16) {
            SignedOutHeader(
                symbolName: AlibabaMenuBarLabel.symbolName,
                fallbackSymbol: "ring.dashed",
                title: String(localized: "Set up Alibaba"),
                subtitle: String(localized: "Shows your Token Plan usage using the bl command. A small helper script is needed."),
                actionTitle: String(localized: "Set up…"),
                action: { WindowRouter.shared.open(.setupAlibaba) }
            )

            if let problem = viewModel.setupProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            SharedMenuFooter(
                providers: providers,
                preferences: preferences,
                isRefreshing: false,
                nextRefreshAt: nil,
                refreshAction: nil
            )
            .padding(.horizontal, -16)
        }
        .padding()
    }

    private func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

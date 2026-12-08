import SwiftUI

/// The MiniMax dropdown. House geometry (320pt, 16pt insets) and header order: title, identity
/// with the demo marker, the session time line. Then the Token Plan's windows, one group per pool
/// the API reports — today only `general`, whose name is then not shown. No log-out row: like
/// OpenCode, the key is removed from Settings. No status pill: MiniMax has no public status page.
struct MiniMaxMenuBarView: View {
    @Bindable var viewModel: MiniMaxViewModel
    @Bindable var providers: EnabledProviders
    @Bindable var preferences: GlobalPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if viewModel.connectionState.hasKey {
                connectedContent
            } else {
                disconnectedContent
            }
        }
        .frame(width: 320)
        .padding(.bottom, 10)
    }

    // MARK: - Connected

    @ViewBuilder
    private var connectedContent: some View {
        header
            .padding()

        Divider()

        VStack(alignment: .leading, spacing: 12) {
            if case .invalidKey(_, let reason) = viewModel.connectionState {
                // The key was refused: no figures, only the reason and the way out. The key and
                // the snapshot stay stored until the user replaces or removes the key.
                banner(reason)
                Button(String(localized: "Replace key")) {
                    WindowRouter.shared.open(.connectMiniMax)
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
            } else if let usage = viewModel.snapshot.usage {
                usageSection(usage)
            } else {
                Text(String(localized: "No usage data yet"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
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
            Text(String(localized: "PlanMonitor for MiniMax"))
                .font(.headline)

            if let identity = viewModel.identityLabel {
                HStack(spacing: 4) {
                    Text(verbatim: identity)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if viewModel.isDemoMode {
                        Text(verbatim: "• \(String(localized: "Demo"))")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            SessionTimeLine(text: viewModel.dailySessionFormatted)
        }
    }

    // MARK: - Token Plan

    /// Each pool's 5-hour window (plain bar) above its weekly one (seven segments), both with the
    /// pace marker.
    private func usageSection(_ usage: MiniMaxUsage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "Token Plan")
                .font(.subheadline.weight(.semibold))
            ForEach(usage.models) { model in
                if usage.models.count > 1 {
                    Text(verbatim: model.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if let fiveHour = model.fiveHour {
                    MiniMaxWindowCard(
                        title: String(localized: "5-hour limit"),
                        window: fiveHour,
                        windowDuration: MiniMaxUsage.fiveHourDuration
                    )
                }
                if let weekly = model.weekly {
                    MiniMaxWindowCard(
                        title: String(localized: "Weekly limit"),
                        window: weekly,
                        showsWeekday: true,
                        segments: 7,
                        windowDuration: MiniMaxUsage.weeklyDuration
                    )
                }
            }
            if usage.isExhausted {
                Text(String(localized: "MiniMax requests are paused until the limit resets."))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func banner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
            Text(message).font(.caption)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Status rows

    /// Error, then staleness. No "Updated …" line: the footer's countdown already says when the
    /// next poll is.
    @ViewBuilder
    private var statusRows: some View {
        if let error = viewModel.errorMessage, !isShownInBanner(error) {
            statusText(error, tint: .red)
        }
        if let updated = viewModel.lastUpdated, viewModel.isStale, !isKeyRejected {
            statusText(String(localized: "Stale — last updated \(relative(updated))"), tint: .secondary)
        }
    }

    private var isKeyRejected: Bool {
        if case .invalidKey = viewModel.connectionState { return true }
        return false
    }

    private func isShownInBanner(_ message: String) -> Bool {
        if case .invalidKey(_, let reason) = viewModel.connectionState { return reason == message }
        return false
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

    // MARK: - Disconnected

    @ViewBuilder
    private var disconnectedContent: some View {
        VStack(spacing: 16) {
            SignedOutHeader(
                symbolName: MiniMaxMenuBarLabel.symbolName,
                fallbackSymbol: "ring.dashed",
                title: String(localized: "Connect MiniMax"),
                subtitle: String(localized: "Track your MiniMax Token Plan limits from the menu bar"),
                actionTitle: String(localized: "Connect"),
                action: { WindowRouter.shared.open(.connectMiniMax) }
            )

            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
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

import SwiftUI

/// One gauge on two lines, for the grouped dropdown: title, used % and short reset over a
/// full-width bar.
/// Provider-neutral — each provider passes its own used fraction and its own severity colour,
/// so no provider's counters are ever read with another's model. Dropdown gauges always show
/// *used*, and so does this.
struct CompactGaugeRow: View {
    let title: String
    /// Used share, 0…1. Values outside are clamped, so it never prints above 100%.
    let fraction: Double
    let color: Color
    var resetsAt: Date? = nil
    /// Daily segment hints, exactly as the provider's dropdown draws this bar. `nil` is the plain bar.
    var segments: Int? = nil
    /// The white pace marker, 0…1 (`UsageWindowKind.elapsedFraction`), as the dropdown passes it.
    var marker: Double? = nil
    /// What the bar draws when it differs from the printed figure (Alibaba's virtual week, a zoom of
    /// the month: the bar is the zoomed fill, the figure the month's %). `nil` draws `fraction`.
    var barFraction: Double? = nil
    /// A monthly gauge: its reset is written as a date, "10/ene/2027", until it is under seven
    /// days away (`ResetCaption.monthlyDate`).
    var monthly = false
    var dimmed = false

    /// Fixed right-aligned columns, so the figures line up across every provider's section. The
    /// title takes the rest of line 1 (~180pt of the 288pt row): "Límite adicional de 5 horas"
    /// fits whole, unshrunk.
    static let percentWidth: CGFloat = 34
    static let resetWidth: CGFloat = 58
    /// The dropdowns' bar height, so the notches and the marker read the same.
    static let barHeight: CGFloat = 6

    var body: some View {
        let clamped = Self.clamped(fraction)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: Self.percentText(clamped))
                    .font(.caption.monospacedDigit())
                    .frame(width: Self.percentWidth, alignment: .trailing)
                Text(verbatim: Self.resetText(resetsAt, monthly: monthly) ?? "")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    // A monthly date ("10/ene/2027") measures 56–66pt, more than the column's 58:
                    // drawn at its own width it is never cut to "…" and at most fills the 8pt
                    // gap on its left, so the columns stay where they are.
                    .fixedSize()
                    .frame(width: Self.resetWidth, alignment: .trailing)
            }
            // The whole row width, as wide as the dropdowns' bars.
            bar(Self.clamped(barFraction ?? fraction))
        }
        // With the sections' 4pt spacing, 8pt between rows.
        .padding(.top, 4)
        .opacity(dimmed ? 0.55 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(Self.percentText(clamped))
    }

    /// The same bar components the dropdowns use — `SegmentedUsageBar` (notches, white marker)
    /// or the plain `UsageBar` — never a re-drawn copy.
    @ViewBuilder
    private func bar(_ clamped: Double) -> some View {
        if let segments {
            SegmentedUsageBar(fraction: clamped, color: color, segments: segments, height: Self.barHeight, marker: marker)
        } else {
            UsageBar(fraction: clamped, color: color, height: Self.barHeight)
        }
    }

    nonisolated static func clamped(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
    }

    /// Integer interpolation, never the locale, and truncated like every dropdown's "N% used".
    nonisolated static func percentText(_ clamped: Double) -> String {
        // The epsilon undoes the round trip through a fraction (29 / 100 * 100 = 28.999…), so a
        // whole percent the dropdown prints as 29 is 29 here too.
        "\(Int(clamped * 100 + 1e-9))%"
    }

    /// "42m" under an hour, "2h 05m" under a day, otherwise the weekday and time ("thu 9:00"),
    /// in `ResetCaption.formattedMoment`'s style. Nothing for a missing or past date, or for a
    /// window that has not started (its reset is just "now plus the window" and would move
    /// with every poll). A monthly gauge seven days or more from its reset prints the date
    /// instead, "10/ene/2027".
    static func resetText(_ date: Date?, monthly: Bool = false, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let remaining = date.timeIntervalSince(now)
        guard remaining > 0, !ResetCaption.isUnstartedWindow(date, now: now) else { return nil }
        if monthly, let day = ResetCaption.monthlyDate(date, now: now) {
            return day
        }
        let totalMinutes = max(1, Int((remaining / 60).rounded(.down)))
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }
        if remaining < 24 * 3600 {
            return "\(totalMinutes / 60)h \(String(format: "%02d", totalMinutes % 60))m"
        }
        let weekday = DateFormatter()
        weekday.locale = .current
        weekday.dateFormat = "EEE"
        let time = DateFormatter()
        time.locale = .current
        time.dateFormat = "H:mm"
        let day = weekday.string(from: date).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "\(day) \(time.string(from: date))"
    }
}

/// The first line of every provider's section in the grouped dropdown: name, plan, and — only
/// when something needs attention — a status mark, a stale mark, or the one action that fixes
/// a signed-out or refused state. Operational shows nothing, so the list stays calm.
struct GroupedSectionHeader: View {
    struct Alert {
        let title: String
        let isOutage: Bool
        /// The provider's status page — the same one its dropdown's pill opens.
        let statusPage: URL

        /// "OpenCode degraded — Open status page (status.opencode.ai)".
        var tooltip: String {
            let open = String(localized: "Open status page")
            guard let host = statusPage.host() else { return "\(title) — \(open)" }
            return "\(title) — \(open) (\(host))"
        }
    }

    let title: String
    var detail: String? = nil
    var alert: Alert? = nil
    /// When the figures below were last good, while they are stale.
    var staleSince: Date? = nil
    var isDemo = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    /// A second action beside the first (Codex's "By terminal", 2026-12-09). With both set, the two
    /// buttons sit side by side at mini size; with it nil the header is exactly as before.
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    /// Settings › Grouped menu › Provider name size, set by `GroupedMenuBarView`.
    @Environment(\.groupedTitleSize) private var titleSize
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: titleSize.points, weight: .semibold))
            if let detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if isDemo {
                Text(verbatim: "• \(String(localized: "Demo"))")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 4)
            if let staleSince {
                let text = String(localized: "Stale — last updated \(Self.relative(staleSince))")
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(text)
                    .accessibilityLabel(text)
            }
            if let alert {
                // A link to the status page, as the dropdown's pill is: `.plain` keeps the mark
                // exactly as drawn, and `openURL` hands off to the default browser.
                Button {
                    openURL(alert.statusPage)
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(alert.isOutage ? Color.red : Color.orange)
                }
                .buttonStyle(.plain)
                .help(alert.tooltip)
                .accessibilityLabel(alert.tooltip)
            }
            if let actionTitle, let action {
                if let secondaryActionTitle, let secondaryAction {
                    HStack(spacing: 4) {
                        Button(actionTitle, action: action)
                        Button(secondaryActionTitle, action: secondaryAction)
                    }
                    .controlSize(.mini)
                } else {
                    Button(actionTitle, action: action)
                        .controlSize(.small)
                }
            }
        }
    }

    private static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// A one-line message under a section header: an error, a reason, a neutral note.
struct GroupedSectionNote: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(tint)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

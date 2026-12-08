import SwiftUI

/// One Token Plan window: title and used %, the bar with the pace marker, and the reset.
/// `OpenCodeWindowCard`, copied and renamed — one module is one namespace — with its colour from
/// `MiniMaxSeverity` and an exhausted window saying so in red instead of a bare `100%`.
struct MiniMaxWindowCard: View {
    let title: String
    let window: MiniMaxWindow
    /// The weekly window also names the weekday and time it resets.
    var showsWeekday = false
    /// Segment hints, one per day for the weekly window. `nil` draws the plain bar.
    var segments: Int?
    /// Length of the window, which with `resetsAt` gives the pace marker.
    var windowDuration: TimeInterval?

    private var barFraction: Double {
        min(max(window.effectivePercent / 100, 0), 1)
    }

    private var color: Color {
        MiniMaxSeverity(window.effectivePercent / 100).color
    }

    private var paceFraction: Double? {
        UsageWindowKind.elapsedFraction(resetsAt: window.resetsAt, duration: windowDuration)
    }

    private var percentText: String {
        window.isExhausted
            ? String(localized: "Limit reached")
            : "\(Int(window.usedPercent))% \(String(localized: "used"))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text(percentText)
                    .font(.subheadline)
                    .foregroundStyle(color)
            }
            // One segment is the plain bar; it still carries the white marker, as every window the
            // Service exports with `expected` must.
            SegmentedUsageBar(fraction: barFraction, color: color, segments: segments ?? 1, marker: paceFraction)
            if let resetsAt = window.resetsAt {
                HStack {
                    Text(verbatim: "\(String(localized: "Resets")) \(formattedReset(resetsAt))")
                    if showsWeekday {
                        Spacer()
                        Text(weekdayAndTime(resetsAt))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(percentText)
    }

    private func formattedReset(_ date: Date) -> String {
        let remaining = date.timeIntervalSinceNow
        guard remaining > 0 else { return String(localized: "soon") }
        return ResetCountdown.format(interval: remaining)
    }

    private func weekdayAndTime(_ date: Date) -> String {
        let weekday = DateFormatter()
        weekday.locale = .current
        weekday.dateFormat = "EEEE"
        let time = DateFormatter()
        time.locale = .current
        time.dateFormat = "H:mm"
        return "\(weekday.string(from: date).lowercased()) \(time.string(from: date))"
    }
}

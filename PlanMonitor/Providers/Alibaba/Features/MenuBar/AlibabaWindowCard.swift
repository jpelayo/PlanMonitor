import SwiftUI

/// One Token Plan window: title and used %, the bar with the pace marker, the reset, and the
/// credits line. `MiniMaxWindowCard`, copied and renamed — one module is one namespace — plus the
/// "1247.57 / 80000 credits" caption when bl reports both counts.
struct AlibabaWindowCard: View {
    let window: AlibabaWindow

    private var barFraction: Double {
        min(max(window.effectivePercent / 100, 0), 1)
    }

    private var color: Color {
        AlibabaSeverity(window.effectivePercent / 100).color
    }

    private var paceFraction: Double? {
        UsageWindowKind.elapsedFraction(resetsAt: window.resetsAt, duration: window.markerDuration(at: Date()))
    }

    private var percentText: String {
        window.isExhausted
            ? String(localized: "Limit reached")
            : "\(Int(window.usedPercent))% \(String(localized: "used"))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(window.title)
                    .font(.subheadline)
                Spacer()
                Text(percentText)
                    .font(.subheadline)
                    .foregroundStyle(color)
            }
            // One segment is the plain bar; it still carries the white marker, as every window the
            // Service exports with `expected` must.
            SegmentedUsageBar(fraction: barFraction, color: color, segments: window.segments ?? 1, marker: paceFraction)
            if let credits = window.creditsText {
                Text(String(localized: "\(credits) credits"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let resetsAt = window.resetsAt {
                HStack {
                    Text(verbatim: "\(String(localized: "Resets")) \(formattedReset(resetsAt))")
                    if window.isWeekly || window.isVirtual {
                        Spacer()
                        Text(weekdayAndTime(resetsAt))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(window.title)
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

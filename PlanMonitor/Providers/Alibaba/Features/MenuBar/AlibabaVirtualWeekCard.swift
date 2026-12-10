import SwiftUI

/// The monthly gauge zoomed onto the days around its white line and its use line
/// (`AlibabaVirtualWeek`). Title and the **month's** "N% used"; the bar is the zoomed window, one
/// segment per day, with the month's white line. No reset and no credits: they are the monthly
/// card's, just below.
struct AlibabaVirtualWeekCard: View {
    let zoom: AlibabaVirtualWeek

    private var color: Color {
        AlibabaSeverity(zoom.monthPercent / 100).color
    }

    private var percentText: String {
        zoom.monthExhausted
            ? String(localized: "Limit reached")
            : "\(Int(zoom.monthPercent))% \(String(localized: "used"))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(String(localized: "Virtual weekly limit"))
                    .font(.subheadline)
                Spacer()
                Text(percentText)
                    .font(.subheadline)
                    .foregroundStyle(color)
            }
            SegmentedUsageBar(fraction: zoom.fill, color: color, segments: zoom.days, marker: zoom.marker)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Virtual weekly limit"))
        .accessibilityValue(percentText)
    }
}

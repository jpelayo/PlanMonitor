import SwiftUI

/// "Resets in 3d 4h" with, for multi-day windows, the absolute moment right-aligned
/// ("sunday 15:00"). Renders nothing when the countdown is empty, which also suppresses the
/// bare "Resets " an already-passed date used to produce. The moment is hidden while a window
/// has not started yet (the reset sits exactly one full window away), because that date is
/// just "now plus the window length" and would move with every poll.
struct ResetCaption: View {
    let countdown: String?
    var moment: Date? = nil

    var body: some View {
        if let countdown, !countdown.isEmpty {
            HStack {
                Text(verbatim: "\(String(localized: "Resets")) \(countdown)")
                if let moment, !Self.isUnstartedWindow(moment) {
                    Spacer()
                    Text(Self.formattedMoment(moment))
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    static func isUnstartedWindow(_ resetAt: Date, now: Date = Date()) -> Bool {
        let remaining = resetAt.timeIntervalSince(now)
        let windows: [TimeInterval] = [5 * 3600, 7 * 24 * 3600]
        return windows.contains { abs(remaining - $0) <= 60 }
    }

    /// A monthly gauge's deadline as "10/ene/2027" (user rule, 2026-12-10): seven days or more
    /// away, a weekday and a time say nothing. Nil nearer than that — the caller keeps the form
    /// it already had. Day and year are fixed digits in a fixed order, never the locale's; only
    /// the month's short name is the language's, lowercased and without a dot, as the weekday is.
    static func monthlyDate(_ date: Date, now: Date = Date(), locale: Locale = .current) -> String? {
        guard date.timeIntervalSince(now) >= 7 * 24 * 3600 else { return nil }
        let gregorian = Calendar(identifier: .gregorian)
        let digits = DateFormatter()
        digits.locale = Locale(identifier: "en_US_POSIX")
        digits.calendar = gregorian
        let name = DateFormatter()
        name.locale = locale
        name.calendar = gregorian
        name.dateFormat = "MMM"
        digits.dateFormat = "dd"
        let day = digits.string(from: date)
        digits.dateFormat = "yyyy"
        let year = digits.string(from: date)
        let month = name.string(from: date).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "\(day)/\(month)/\(year)"
    }

    static func formattedMoment(_ date: Date) -> String {
        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = .current
        weekdayFormatter.dateFormat = "EEEE"
        let timeFormatter = DateFormatter()
        timeFormatter.locale = .current
        timeFormatter.dateFormat = "H:mm"
        return "\(weekdayFormatter.string(from: date).lowercased()) \(timeFormatter.string(from: date))"
    }
}

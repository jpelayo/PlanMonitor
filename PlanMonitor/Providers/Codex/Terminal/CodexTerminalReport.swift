import Foundation

/// Reads the `"id":2` line `codex app-server` answers to `account/rateLimits/read` (codex 0.175.0,
/// 2026-12-09) into the same `CodexUsageData` the web route fills, so every view stays as it is.
///
/// - The `codex` limit: a window of 300 minutes or less is the 5-hour slot, a week (10080) the
///   7-day slot; `usedPercent` is 0–100, `resetsAt` in seconds.
/// - Other limit ids: the first short window is slot 3 (`sevenDayOpus*`, the model 5-hour bucket),
///   the first weekly one slot 4 (`sevenDaySonnet*`), named by `limitName`, else the id.
/// - `planType` maps as the web route maps it; `rateLimitResetCredits.availableCount` is the
///   resets line. No money: the reply's credits are not in the web route's units.
/// Lenient: a number may come as a string; a missing field is nil, never 0.
nonisolated enum CodexTerminalReport {
    static let primaryLimitID = "codex"

    struct Window: Equatable {
        var usedPercent: Double
        var minutes: Int?
        var resetsAt: Date?
        var name: String?

        var isShort: Bool { (minutes ?? 0) > 0 && (minutes ?? 0) <= 24 * 60 }
        var isWeekly: Bool { (minutes ?? 0) >= 6 * 24 * 60 && (minutes ?? 0) <= 8 * 24 * 60 }
    }

    static func parse(_ data: Data) throws(CodexTerminalError) -> CodexUsageData {
        // The script prints one line; tolerate others (notifications) by taking the "id":2 one.
        let lines = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        var reply: [String: Any]?
        for line in lines {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let id = object["id"] as? NSNumber, id.intValue == 2 { reply = object; break }
        }
        guard let reply else { throw .reportChanged }

        if let error = reply["error"] as? [String: Any] {
            let message = ((error["message"] as? String) ?? "").lowercased()
            let signIn = ["login", "log in", "logged", "auth", "sign in", "signed", "sign-in", "token"]
            throw signIn.contains(where: message.contains) ? .notSignedIn : .reportChanged
        }
        guard let result = reply["result"] as? [String: Any],
              let rateLimits = result["rateLimits"] as? [String: Any] else {
            throw .reportChanged
        }

        var short: Window?
        var weekly: Window?
        assign(windows(of: rateLimits, named: nil), short: &short, weekly: &weekly)
        guard short != nil || weekly != nil else { throw .reportChanged }

        // Other limits, in a stable order: the first short and first weekly ones fill slots 3 and 4.
        var modelShort: Window?
        var modelWeekly: Window?
        if let byID = result["rateLimitsByLimitId"] as? [String: Any] {
            let primaryID = (rateLimits["limitId"] as? String) ?? primaryLimitID
            for key in byID.keys.sorted() where key != primaryID {
                guard let limit = byID[key] as? [String: Any] else { continue }
                let name = (limit["limitName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
                assign(windows(of: limit, named: name), short: &modelShort, weekly: &modelWeekly)
            }
        }

        let resetCredits = (result["rateLimitResetCredits"] as? [String: Any]).flatMap { number($0["availableCount"]) }.map { Int($0) }

        return CodexUsageData(
            fiveHourUtilization: short?.usedPercent,
            fiveHourResetsAt: short?.resetsAt,
            sevenDayUtilization: weekly?.usedPercent,
            sevenDayResetsAt: weekly?.resetsAt,
            sevenDayOpusUtilization: modelShort?.usedPercent,
            sevenDayOpusResetsAt: modelShort?.resetsAt,
            sevenDayOpusName: modelShort?.name,
            sevenDaySonnetUtilization: modelWeekly?.usedPercent,
            sevenDaySonnetResetsAt: modelWeekly?.resetsAt,
            sevenDaySonnetName: modelWeekly?.name,
            extraUsageUtilization: nil,
            extraUsageResetsAt: nil,
            extraUsageName: nil,
            planTier: planTier(from: rateLimits["planType"] as? String),
            prepaidCreditsRemaining: nil,
            prepaidCreditsTotal: nil,
            prepaidCreditsCurrency: nil,
            prepaidAutoReloadEnabled: nil,
            overageMonthlyLimit: nil,
            overageUsedCredits: nil,
            overageCurrency: nil,
            overageEnabled: nil,
            overageOutOfCredits: nil,
            resetCreditsAvailable: resetCredits
        )
    }

    /// A limit's `primary` and `secondary` windows, in that order.
    static func windows(of limit: [String: Any], named name: String?) -> [Window] {
        ["primary", "secondary"].compactMap { key in
            guard let window = limit[key] as? [String: Any],
                  let used = number(window["usedPercent"]) else { return nil }
            return Window(
                usedPercent: min(max(used, 0), 100),
                minutes: number(window["windowDurationMins"]).map { Int($0) },
                resetsAt: number(window["resetsAt"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
                name: name
            )
        }
    }

    private static func assign(_ windows: [Window], short: inout Window?, weekly: inout Window?) {
        for window in windows {
            if window.isShort, short == nil { short = window }
            else if window.isWeekly, weekly == nil { weekly = window }
        }
    }

    /// `CodexUsagePollingService.determinePlanTier`, copied rather than shared.
    static func planTier(from label: String?) -> CodexPlanTier {
        guard let label else { return .unknown }
        let tier = label.lowercased()
        if tier.contains("enterprise") { return .enterprise }
        if tier.contains("team") || tier.contains("business") { return .team }
        if tier.contains("pro") || tier.contains("plus") { return .pro }
        if tier.contains("max") { return .max }
        if tier.contains("free") { return .free }
        return .unknown
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber where !(number === kCFBooleanTrue || number === kCFBooleanFalse):
            return number.doubleValue.isFinite ? number.doubleValue : nil
        case let string as String:
            return Double(string.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
        default:
            return nil
        }
    }
}

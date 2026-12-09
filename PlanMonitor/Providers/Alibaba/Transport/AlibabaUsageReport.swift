import Foundation

/// Reads what `bl console call --api zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage --output json`
/// prints: the gateway's whole reply, figures at `data.DataV2.data.data` (bl 2.21.0, 2026-12-09).
/// Also reads bl's own error object, `{"error":{"code":3,…}}`, which the script prints on failure.
/// Lenient: a number may come as a string, and a missing field is nil — never 0.
nonisolated enum AlibabaUsageReport {
    /// bl's exit code, and `error.code`, when no console token is stored.
    static let notSignedInCode = 3

    private static let fieldPattern = try! NSRegularExpression(
        pattern: #"^per(\d+)(Hour|Day|Week|Month)(Percentage|ResetTime|UsedCredits|TotalCredits)$"#
    )

    static func parse(_ data: Data) throws(AlibabaRunError) -> AlibabaUsage {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw .reportChanged
        }
        if let error = root["error"] as? [String: Any] {
            throw number(error["code"]).map { Int($0) } == notSignedInCode ? .notSignedIn : .reportChanged
        }
        guard let gateway = root["data"] as? [String: Any] else { throw .reportChanged }
        if isNotLoggedIn(gateway) { throw .notSignedIn }
        if let success = gateway["success"] as? Bool, !success { throw .reportChanged }

        guard let dataV2 = gateway["DataV2"] as? [String: Any],
              let inner = dataV2["data"] as? [String: Any] else {
            throw .reportChanged
        }
        if isNotLoggedIn(inner) { throw .notSignedIn }
        if let success = inner["success"] as? Bool, !success { throw .reportChanged }
        // A successful reply with no figures: the account has no Token Plan.
        guard let fields = inner["data"] as? [String: Any] else {
            if inner["data"] == nil || inner["data"] is NSNull { throw .noPlan }
            throw .reportChanged
        }
        let windows = windows(from: fields)
        guard !windows.isEmpty else { throw .noPlan }
        return AlibabaUsage(windows: windows)
    }

    static func windows(from fields: [String: Any]) -> [AlibabaWindow] {
        struct Partial {
            var count: Int
            var unit: AlibabaWindow.Unit
            var percentage: Double?
            var reset: Double?
            var used: Double?
            var total: Double?
        }
        var partials: [String: Partial] = [:]
        for (name, value) in fields {
            let range = NSRange(name.startIndex..., in: name)
            guard let match = fieldPattern.firstMatch(in: name, range: range),
                  let countRange = Range(match.range(at: 1), in: name),
                  let unitRange = Range(match.range(at: 2), in: name),
                  let kindRange = Range(match.range(at: 3), in: name),
                  let count = Int(name[countRange]),
                  let unit = AlibabaWindow.Unit(rawValue: String(name[unitRange])) else { continue }
            let key = "per\(count)\(unit.rawValue)"
            var partial = partials[key] ?? Partial(count: count, unit: unit)
            let figure = number(value)
            switch name[kindRange] {
            case "Percentage": partial.percentage = figure
            case "ResetTime": partial.reset = figure
            case "UsedCredits": partial.used = figure
            default: partial.total = figure
            }
            partials[key] = partial
        }
        return partials.compactMap { key, partial in
            guard let percentage = partial.percentage else { return nil }
            return AlibabaWindow(
                key: key,
                count: partial.count,
                unit: partial.unit,
                usedFraction: max(percentage, 0),
                resetsAt: partial.reset.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil },
                usedCredits: partial.used,
                totalCredits: partial.total
            )
        }
    }

    private static func isNotLoggedIn(_ object: [String: Any]) -> Bool {
        for key in ["errorCode", "code"] {
            if let code = object[key] as? String, code.contains("NotLogined") { return true }
        }
        return false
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

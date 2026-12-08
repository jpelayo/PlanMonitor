import Foundation

/// `GET https://api.minimax.io/v1/token_plan/remains` with a Token Plan key, captured 2026-12-08:
///
///     {"model_remains":[{"start_time":1796734366855,"end_time":1796752366855,"remains_time":17999991,
///       "current_interval_total_count":0,"current_interval_usage_count":0,"model_name":"general",
///       "current_weekly_total_count":0,"current_weekly_usage_count":0,
///       "weekly_start_time":1796731211022,"weekly_end_time":1797336011022,"weekly_remains_time":601644158,
///       "current_interval_status":1,"current_interval_remaining_percent":100,
///       "current_weekly_status":1,"current_weekly_remaining_percent":96}],
///      "base_resp":{"status_code":0,"status_msg":"success"}}
///
/// A wrong or missing key answers HTTP 200 with `base_resp.status_code` 1004.
///
/// Read leniently, because MiniMax's own console and older plans name the figures differently.
/// A window's used % comes from, in order:
/// 1. `*_used_percent` — a number or a string such as `"1%"` (the console's `remains_percent`);
/// 2. `100 − *_remaining_percent` — this endpoint, as captured;
/// 3. the counts, when `total > 0`: `usage_count` holds what is **left** (MiniMax-M2 issue #99).
/// Times are epoch milliseconds; a value below 1e12 is read as seconds. A window with no figure
/// is not reported, never read as 0%.
nonisolated struct MiniMaxRemainsResponse: Decodable, Sendable {
    let modelRemains: [Model]?
    let baseResp: BaseResp?

    private enum CodingKeys: String, CodingKey {
        case modelRemains = "model_remains"
        case baseResp = "base_resp"
    }

    nonisolated struct BaseResp: Decodable, Sendable {
        let statusCode: Int?

        private enum CodingKeys: String, CodingKey {
            case statusCode = "status_code"
        }
    }

    nonisolated struct Model: Decodable, Sendable {
        let name: String?
        let fiveHour: MiniMaxWindow?
        let weekly: MiniMaxWindow?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: MiniMaxAnyKey.self)
            name = c.string("model_name")
            fiveHour = Self.window(
                c,
                prefix: "current_interval",
                end: "end_time",
                remains: "remains_time"
            )
            weekly = Self.window(
                c,
                prefix: "current_weekly",
                end: "weekly_end_time",
                remains: "weekly_remains_time"
            )
        }

        private static func window(
            _ c: KeyedDecodingContainer<MiniMaxAnyKey>,
            prefix: String,
            end: String,
            remains: String
        ) -> MiniMaxWindow? {
            guard let used = usedPercent(c, prefix: prefix), used.isFinite else { return nil }
            let resetsAt: Date?
            if let end = c.number(end), end > 0 {
                resetsAt = MiniMaxRemainsResponse.date(epoch: end)
            } else if let remains = c.number(remains), remains > 0 {
                resetsAt = Date().addingTimeInterval(remains / 1000)
            } else {
                resetsAt = nil
            }
            return MiniMaxWindow(
                usedPercent: used,
                resetsAt: resetsAt,
                isExhausted: c.number("\(prefix)_status") == 2
            )
        }

        private static func usedPercent(_ c: KeyedDecodingContainer<MiniMaxAnyKey>, prefix: String) -> Double? {
            if let used = c.percent("\(prefix)_used_percent") {
                return used
            }
            if let remaining = c.percent("\(prefix)_remaining_percent") {
                return 100 - remaining
            }
            if let total = c.number("\(prefix)_total_count"), total > 0,
               let left = c.number("\(prefix)_usage_count"), left >= 0 {
                return (total - min(left, total)) / total * 100
            }
            return nil
        }
    }

    /// `nil` when the reply carries no readable window — a key without a Token Plan.
    var usage: MiniMaxUsage? {
        let models = (modelRemains ?? []).compactMap { model -> MiniMaxModelUsage? in
            guard model.fiveHour != nil || model.weekly != nil else { return nil }
            return MiniMaxModelUsage(
                name: model.name ?? MiniMaxUsage.generalModel,
                fiveHour: model.fiveHour,
                weekly: model.weekly
            )
        }
        return models.isEmpty ? nil : MiniMaxUsage(models: models)
    }

    static func date(epoch value: Double) -> Date {
        Date(timeIntervalSince1970: value < 1e12 ? value : value / 1000)
    }
}

/// Any key, so one model's fields can be read by computed names.
nonisolated struct MiniMaxAnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private extension KeyedDecodingContainer where K == MiniMaxAnyKey {
    nonisolated func string(_ key: String) -> String? {
        try? decodeIfPresent(String.self, forKey: MiniMaxAnyKey(stringValue: key))
    }

    /// A JSON number, or a numeric string.
    nonisolated func number(_ key: String) -> Double? {
        let k = MiniMaxAnyKey(stringValue: key)
        if let value = try? decodeIfPresent(Double.self, forKey: k) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: k) {
            return Double(text.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// A number, or a string with or without a trailing `%`. Negative values mean "not counted".
    nonisolated func percent(_ key: String) -> Double? {
        let k = MiniMaxAnyKey(stringValue: key)
        let value: Double?
        if let number = try? decodeIfPresent(Double.self, forKey: k) {
            value = number
        } else if let text = try? decodeIfPresent(String.self, forKey: k) {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            value = Double(trimmed.hasSuffix("%") ? String(trimmed.dropLast()) : trimmed)
        } else {
            value = nil
        }
        guard let value, value >= 0 else { return nil }
        return value
    }
}

import Foundation

/// The Service's JSON, built by hand so the output is exactly what the contract says: keys in a
/// fixed order, no whitespace, integers as integers, and decimals written with a dot and at most
/// the digits asked for — never through the locale (the platform number rule, CLAUDE.md).
nonisolated indirect enum ServiceJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    /// A decimal written with at most `places` digits after the dot, trailing zeros dropped.
    case decimal(Double, places: Int)
    case string(String)
    case array([ServiceJSON])
    /// Ordered: the keys come out as written.
    case object([Member])

    nonisolated struct Member: Sendable, Equatable {
        let key: String
        let value: ServiceJSON
    }

    // MARK: Building

    static let emptyObject = ServiceJSON.object([Member]())

    /// An object from optional members: a `nil` value is left out, never written as `null`.
    static func object(_ members: [(String, ServiceJSON?)]) -> ServiceJSON {
        .object(members.compactMap { key, value in value.map { Member(key: key, value: $0) } })
    }

    subscript(key: String) -> ServiceJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let value): value
        case .decimal(let value, _) where value.rounded() == value: Int(value)
        default: nil
        }
    }

    // MARK: Writing

    var encoded: String {
        var out = ""
        write(into: &out)
        return out
    }

    var data: Data { Data(encoded.utf8) }

    private func write(into out: inout String) {
        switch self {
        case .null:
            out += "null"
        case .bool(let value):
            out += value ? "true" : "false"
        case .int(let value):
            out += String(value)
        case .decimal(let value, let places):
            out += Self.format(value, places: places)
        case .string(let value):
            Self.writeString(value, into: &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(into: &out)
            }
            out += "]"
        case .object(let members):
            out += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { out += "," }
                Self.writeString(member.key, into: &out)
                out += ":"
                member.value.write(into: &out)
            }
            out += "}"
        }
    }

    /// `String(format:)` with no locale writes a dot. Trailing zeros go: `0.70` → `0.7`, `3.00` → `3`.
    static func format(_ value: Double, places: Int) -> String {
        guard value.isFinite else { return "null" }
        var text = String(format: "%.\(max(0, places))f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    private static func writeString(_ value: String, into out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }

    // MARK: Reading (MCP requests)

    /// Parses a request body. Numbers keep their kind — an integer id stays an integer — because
    /// JSON-RPC requires the response `id` to match the request's exactly.
    static func parse(_ data: Data) -> ServiceJSON? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return from(object)
    }

    private static func from(_ object: Any) -> ServiceJSON? {
        switch object {
        case is NSNull:
            return .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            if CFNumberIsFloatType(number) { return .decimal(number.doubleValue, places: 6) }
            return .int(number.intValue)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(array.compactMap(from))
        case let dictionary as [String: Any]:
            // Request objects are read by key, never re-emitted, so their order does not matter.
            let members = dictionary.keys.sorted().compactMap { key in
                from(dictionary[key]!).map { Member(key: key, value: $0) }
            }
            return .object(members)
        default:
            return nil
        }
    }
}

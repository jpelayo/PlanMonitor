import Foundation

/// A MiniMax Token Plan key (Account › Token Plan, `sk-cp-…`). Stored only after the API accepted it.
nonisolated struct MiniMaxAPIKey: VersionedCredentialPayload, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var key: String
    var validatedAt: Date

    init(key: String, validatedAt: Date = Date()) {
        self.schemaVersion = Self.currentSchemaVersion
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.validatedAt = validatedAt
    }

    /// What Settings shows to tell keys apart: the kind (`sk-cp-`) and the last four characters,
    /// `sk-cp-…a1b2`. Shown in Settings and the dropdown only — never exported, never logged.
    var prefix: String? { Self.prefix(of: key) }

    static func prefix(of key: String) -> String? {
        guard looksValid(key) else { return nil }
        let parts = key.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        let kind = parts.count == 3 ? "\(parts[0])-\(parts[1])-" : "sk-"
        return "\(kind)…\(key.suffix(4))"
    }

    /// Shape only; whether the key works is the API's to say.
    static func looksValid(_ key: String) -> Bool {
        key.hasPrefix("sk-") && key.count > 20
            && !key.contains(where: { $0.isWhitespace || $0.isNewline })
    }
}

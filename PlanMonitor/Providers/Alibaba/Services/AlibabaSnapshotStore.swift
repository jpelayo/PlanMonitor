import Foundation

nonisolated struct AlibabaPersistedSnapshot: Codable, Sendable {
    var schemaVersion: Int
    var providerID: ProviderID
    var usage: AlibabaUsage
    var lastUpdated: Date
}

/// The last good reply, so a relaunch or re-enable shows figures at once. `GoogleAISnapshotStore`'s
/// shape, with the provider check that keeps another provider's blob unread.
struct AlibabaSnapshotStore {
    static let schemaVersion = 1
    static let key = "alibaba.persistedSnapshot.v1"

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AlibabaPersistedSnapshot? {
        guard let data = defaults.data(forKey: Self.key),
              let persisted = try? decoder.decode(AlibabaPersistedSnapshot.self, from: data),
              persisted.schemaVersion == Self.schemaVersion,
              persisted.providerID == .alibaba else {
            return nil
        }
        return persisted
    }

    func save(usage: AlibabaUsage, lastUpdated: Date) {
        guard !usage.isEmpty else {
            clear()
            return
        }
        let persisted = AlibabaPersistedSnapshot(
            schemaVersion: Self.schemaVersion,
            providerID: .alibaba,
            usage: usage,
            lastUpdated: lastUpdated
        )
        guard let data = try? encoder.encode(persisted) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}

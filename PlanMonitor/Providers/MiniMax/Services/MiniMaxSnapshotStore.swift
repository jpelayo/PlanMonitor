import Foundation

nonisolated struct MiniMaxPersistedSnapshot: Codable, Sendable {
    var schemaVersion: Int
    var providerID: ProviderID
    var snapshot: MiniMaxSnapshot
    var lastUpdated: Date
}

/// The last good poll, so a relaunch or re-enable shows figures at once and validates in the
/// background. `OpenCodeSnapshotStore`'s shape.
struct MiniMaxSnapshotStore {
    static let schemaVersion = 1
    static let key = "minimax.persistedSnapshot.v1"

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `nil` unless the stored blob is this version **and this provider's**.
    func load() -> MiniMaxPersistedSnapshot? {
        guard let data = defaults.data(forKey: Self.key),
              let persisted = try? decoder.decode(MiniMaxPersistedSnapshot.self, from: data),
              persisted.schemaVersion == Self.schemaVersion,
              persisted.providerID == .minimax else {
            return nil
        }
        return persisted
    }

    func save(snapshot: MiniMaxSnapshot, lastUpdated: Date) {
        guard !snapshot.isEmpty else {
            clear()
            return
        }
        let persisted = MiniMaxPersistedSnapshot(
            schemaVersion: Self.schemaVersion,
            providerID: .minimax,
            snapshot: snapshot,
            lastUpdated: lastUpdated
        )
        guard let data = try? encoder.encode(persisted) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}

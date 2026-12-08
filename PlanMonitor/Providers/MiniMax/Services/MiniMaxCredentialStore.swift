import Foundation

/// Owns exactly one Keychain account: `minimax.apiKey`. The key lives only here and in memory —
/// never in UserDefaults, logs, snapshots, or any `Text` view. Validation happens in the view
/// model before `save` is ever called; this store does not talk to the network.
actor MiniMaxCredentialStore {
    static let account = "minimax.apiKey"

    private let store: CredentialStore<MiniMaxAPIKey>
    private var cached: MiniMaxAPIKey?

    init(secureStore: any SecureStore) {
        store = CredentialStore<MiniMaxAPIKey>(
            store: secureStore,
            provider: .minimax,
            kind: "apiKey",
            account: Self.account,
            onUnreadable: { Task { @MainActor in AppRuntimeState.recordBreadcrumb("credential-minimax-unreadable") } }
        )
    }

    func save(_ credential: MiniMaxAPIKey) async throws {
        try await store.save(credential)
        cached = credential
    }

    func load() async throws -> MiniMaxAPIKey? {
        if let cached { return cached }
        guard let credential = try await store.load(), !credential.key.isEmpty else { return nil }
        cached = credential
        return credential
    }

    /// Deletes only PlanMonitor's copy. The key stays valid at MiniMax — the UI says so, because
    /// "remove" must not be mistaken for "revoke".
    func clear() async {
        cached = nil
        try? await store.delete()
    }
}

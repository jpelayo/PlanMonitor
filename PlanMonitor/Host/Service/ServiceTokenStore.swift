import Foundation
import Security

/// The Service's bearer token, in the Keychain as its own account (plan §2). `CredentialStore`
/// is keyed by `ProviderID`, so the token has this small dedicated store with its own versioned
/// payload; no provider envelope is touched.
///
/// An actor, so first-enable and Regenerate can never interleave. The rules:
/// - generate **only when the item is absent** — a locked Keychain throws, and never leads to a
///   replacement that would silently lock every client out;
/// - Regenerate writes first and returns the new token only once the write succeeded, so a failed
///   write leaves the working token in place.
actor ServiceTokenStore {
    static let account = "service.token"

    private struct Payload: Codable {
        var schemaVersion: Int
        var token: String
    }

    private let secureStore: any SecureStore
    private let generator: @Sendable () -> String?

    init(secureStore: any SecureStore, generator: @escaping @Sendable () -> String? = ServiceTokenStore.randomToken) {
        self.secureStore = secureStore
        self.generator = generator
    }

    /// The stored token, or `nil` when there is none yet.
    func load() async throws -> String? {
        guard let data = try await secureStore.read(account: Self.account) else { return nil }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data), !payload.token.isEmpty else {
            throw SecureStoreError.decodeFailed(account: Self.account)
        }
        return payload.token
    }

    /// The stored token, generating and saving one only if none exists.
    func ensure() async throws -> String {
        if let existing = try await load() { return existing }
        return try await writeNew()
    }

    /// A new token, returned only after it is safely stored.
    func regenerate() async throws -> String {
        try await writeNew()
    }

    private func writeNew() async throws -> String {
        guard let token = generator() else { throw SecureStoreError.unexpected(errSecAllocate) }
        let data = try JSONEncoder().encode(Payload(schemaVersion: 1, token: token))
        try await secureStore.write(
            account: Self.account,
            data: data,
            accessibility: .afterFirstUnlockThisDeviceOnly,
            label: "PlanMonitor Service token"
        )
        return token
    }

    /// 32 random bytes, base64url without padding: 43 characters.
    nonisolated static func randomToken() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

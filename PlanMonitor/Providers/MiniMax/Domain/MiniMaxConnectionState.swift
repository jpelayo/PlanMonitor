import Foundation

/// A Token Plan key has no refresh cycle and no session: connected, or refused.
nonisolated enum MiniMaxConnectionState: Equatable, Sendable {
    case disconnected
    case validating
    case connected(keyPrefix: String)
    /// The API refused the stored key. The snapshot and the key stay stored until the user
    /// replaces or removes the key; no figures are shown meanwhile.
    case invalidKey(keyPrefix: String, reason: String)

    /// Connected or refused: a key is stored.
    var hasKey: Bool {
        switch self {
        case .connected, .invalidKey: true
        case .disconnected, .validating: false
        }
    }

    var keyPrefix: String? {
        switch self {
        case .connected(let prefix), .invalidKey(let prefix, _): prefix
        case .disconnected, .validating: nil
        }
    }
}

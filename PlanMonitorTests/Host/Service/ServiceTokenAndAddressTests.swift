import Foundation
import Network
import Testing
@testable import PlanMonitor

/// A store whose writes can be made to fail, wrapping the in-memory one.
nonisolated final class FlakySecureStore: SecureStore, @unchecked Sendable {
    let inner = InMemorySecureStore()
    private let lock = NSLock()
    private var _failWrites = false
    private var _failReads = false

    var failWrites: Bool {
        get { lock.withLock { _failWrites } }
        set { lock.withLock { _failWrites = newValue } }
    }

    var failReads: Bool {
        get { lock.withLock { _failReads } }
        set { lock.withLock { _failReads = newValue } }
    }

    func read(account: String) async throws -> Data? {
        if failReads { throw SecureStoreError.locked }
        return try await inner.read(account: account)
    }

    func write(account: String, data: Data, accessibility: SecureStoreAccessibility, label: String?) async throws {
        if failWrites { throw SecureStoreError.locked }
        try await inner.write(account: account, data: data, accessibility: accessibility, label: label)
    }

    func delete(account: String) async throws { try await inner.delete(account: account) }
    func attributes(account: String) async throws -> SecureStoreItemAttributes? { try await inner.attributes(account: account) }
}

struct ServiceTokenStoreTests {
    @Test func aTokenIsGeneratedOnlyWhenAbsent() async throws {
        let store = ServiceTokenStore(secureStore: InMemorySecureStore())
        let first = try await store.ensure()
        let second = try await store.ensure()
        #expect(first == second)
        #expect(first.count == 43)
        #expect(!first.contains("+") && !first.contains("/") && !first.contains("="))
    }

    @Test func aLockedKeychainNeverLeadsToAReplacement() async throws {
        let backing = FlakySecureStore()
        let store = ServiceTokenStore(secureStore: backing)
        let original = try await store.ensure()
        backing.failReads = true
        await #expect(throws: SecureStoreError.locked) { try await store.ensure() }
        backing.failReads = false
        #expect(try await store.ensure() == original)
    }

    @Test func aFailedFirstWriteStoresNothing() async throws {
        let backing = FlakySecureStore()
        backing.failWrites = true
        let store = ServiceTokenStore(secureStore: backing)
        await #expect(throws: SecureStoreError.locked) { try await store.ensure() }
        #expect(try await store.load() == nil)
    }

    @Test func aFailedRegenerationKeepsTheWorkingToken() async throws {
        let backing = FlakySecureStore()
        let store = ServiceTokenStore(secureStore: backing)
        let original = try await store.ensure()
        backing.failWrites = true
        await #expect(throws: SecureStoreError.locked) { try await store.regenerate() }
        #expect(try await store.load() == original)
        backing.failWrites = false
        let fresh = try await store.regenerate()
        #expect(fresh != original)
        #expect(try await store.load() == fresh)
    }
}

struct ServiceAddressesTests {
    func interface(_ name: String, _ address: String, up: Bool = true, v4: Bool = true) -> ServiceAddresses.Interface {
        .init(name: name, address: address, isUp: up, isIPv4: v4)
    }

    func ip(_ text: String) -> UInt32 { ServiceNetwork.parse(text)! }

    @Test func networksAreFixedChoicesNotThisMacsAddresses() {
        #expect(ServiceAddresses.choices.map(\.id) == [
            "127.0.0.1", "192.168.0.0/16", "172.16.0.0/12", "10.0.0.0/8", "100.64.0.0/10", "0.0.0.0/0",
        ])
        #expect(ServiceAddresses.bindHost(for: "127.0.0.1") == "127.0.0.1")
        #expect(ServiceAddresses.bindHost(for: "192.168.0.0/16") == "0.0.0.0")
        #expect(ServiceAddresses.admitted(for: "127.0.0.1") == nil)
    }

    @Test func cidrParsingAndMembership() {
        let cgnat = ServiceNetwork(cidr: "100.64.0.0/10")!
        #expect(cgnat.contains(ip("100.64.0.1")) && cgnat.contains(ip("100.127.255.255")))
        #expect(!cgnat.contains(ip("100.128.0.1")) && !cgnat.contains(ip("100.63.255.255")))
        let private172 = ServiceNetwork(cidr: "172.16.0.0/12")!
        #expect(private172.contains(ip("172.31.0.1")) && !private172.contains(ip("172.32.0.1")))
        #expect(ServiceNetwork(cidr: "0.0.0.0/0")!.contains(ip("8.8.8.8")))
        #expect(ServiceNetwork(cidr: "10.0.0.0/33") == nil)
        #expect(ServiceNetwork(cidr: "10.0.0/8") == nil)
        #expect(ServiceNetwork.parse("256.0.0.1") == nil)
        #expect(ServiceNetwork.parse("1.2.3.4 ") == nil)
    }

    @Test func peersOutsideTheNetworkAreRefusedLoopbackAlwaysAdmitted() {
        let lan = ServiceAddresses.admitted(for: ServiceAddresses.lan)
        #expect(ServiceAddresses.admits(ip("192.168.4.7"), in: lan))
        #expect(ServiceAddresses.admits(ip("127.0.0.1"), in: lan))
        #expect(!ServiceAddresses.admits(ip("10.0.0.5"), in: lan))
        #expect(!ServiceAddresses.admits(ip("100.100.1.1"), in: lan))
        let tailscale = ServiceAddresses.admitted(for: ServiceAddresses.tailscale)
        #expect(ServiceAddresses.admits(ip("100.100.1.1"), in: tailscale))
        #expect(!ServiceAddresses.admits(ip("192.168.4.7"), in: tailscale))
    }

    @Test func peerAddressesReadIPv4AndMappedIPv6() {
        #expect(ServiceListener.peerAddress(.hostPort(host: "192.168.1.9", port: 1)) == ip("192.168.1.9"))
        #expect(ServiceListener.peerAddress(.hostPort(host: "::ffff:10.1.2.3", port: 1)) == ip("10.1.2.3"))
        #expect(ServiceListener.peerAddress(.hostPort(host: "fe80::1", port: 1)) == nil)
    }

    @Test func addressesStoredByEarlierBuildsBecomeTheirNetwork() {
        #expect(ServiceAddresses.normalized("127.0.0.1") == "127.0.0.1")
        #expect(ServiceAddresses.normalized("0.0.0.0") == "0.0.0.0/0")
        #expect(ServiceAddresses.normalized("192.168.1.20") == "192.168.0.0/16")
        #expect(ServiceAddresses.normalized("100.101.102.103") == "100.64.0.0/10")
        #expect(ServiceAddresses.normalized("100.10.0.1") == "127.0.0.1")
        #expect(ServiceAddresses.normalized("garbage") == "127.0.0.1")
        #expect(ServiceAddresses.normalized("10.0.0.0/8") == "10.0.0.0/8")
    }

    @Test func urlsUseThisMacsAddressesInsideTheNetwork() {
        let interfaces = [
            interface("lo0", "127.0.0.1"),
            interface("en0", "192.168.1.20"),
            interface("utun4", "100.101.102.103"),
            interface("en3", "192.168.9.9", up: false),
        ]
        #expect(ServiceAddresses.clientHosts(for: "127.0.0.1", among: interfaces) == ["127.0.0.1"])
        #expect(ServiceAddresses.clientHosts(for: "192.168.0.0/16", among: interfaces) == ["192.168.1.20"])
        #expect(ServiceAddresses.clientHosts(for: "0.0.0.0/0", among: interfaces) == ["127.0.0.1", "192.168.1.20", "100.101.102.103"])
        // No address of this Mac in the network right now: 127.0.0.1, which is always admitted.
        #expect(ServiceAddresses.clientHosts(for: "10.0.0.0/8", among: interfaces) == ["127.0.0.1"])
        #expect(ServiceAddresses.hasTailscaleAddress(interfaces))
        #expect(!ServiceAddresses.hasTailscaleAddress([interface("en5", "100.64.0.9")]))
    }
}

struct ServicePreferencesTests {
    @Test func portsAreValidatedAndNeverEqual() {
        withDefaults { defaults in
            let preferences = ServicePreferences(defaults: defaults)
            #expect(preferences.rpcPort == 47820 && preferences.mcpPort == 47821)
            #expect(!preferences.setPort(80, for: .rpc))
            #expect(!preferences.setPort(47821, for: .rpc))
            #expect(preferences.setPort(50000, for: .rpc))
            #expect(preferences.rpcPort == 50000)
            #expect(defaults.integer(forKey: ServicePreferences.Keys.rpcPort) == 50000)
        }
    }

    @Test func nothingIsWrittenUntilChosen() {
        withDefaults { defaults in
            _ = ServicePreferences(defaults: defaults)
            #expect(defaults.object(forKey: ServicePreferences.Keys.listenAddress) == nil)
            #expect(defaults.object(forKey: ServicePreferences.Keys.rpcEnabled) == nil)
        }
    }
}

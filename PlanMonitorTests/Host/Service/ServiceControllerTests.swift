import Foundation
import Testing
@testable import PlanMonitor

@MainActor
@Suite(.serialized)
struct ServiceControllerTests {
    nonisolated static let empty = ServiceDataset(reports: [], known: [], now: Date())

    func make(
        defaults: UserDefaults,
        store: any SecureStore = InMemorySecureStore(),
        interfaces: @escaping () -> [ServiceAddresses.Interface] = { [] },
        canListen: Bool = true
    ) -> ServiceController {
        ServiceController(
            preferences: ServicePreferences(defaults: defaults),
            tokenStore: ServiceTokenStore(secureStore: store),
            appVersion: "1",
            canListen: canListen,
            interfaceProvider: interfaces,
            data: { Self.empty }
        )
    }

    func freePort() -> Int { Int.random(in: 50_000...59_000) }

    func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<150 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func isListening(_ status: ServiceController.Status) -> Bool {
        if case .listening = status { return true }
        return false
    }

    @Test func inertWhileIsolated() async {
        await withDefaultsAsync { defaults in
            let controller = make(defaults: defaults, canListen: false)
            controller.preferences.rpcEnabled = true
            controller.start()
            try? await Task.sleep(for: .milliseconds(100))
            #expect(controller.rpcStatus == .off)
            #expect(controller.token == nil)
        }
    }

    @Test func listensOnceTheTokenIsStoredAndStops() async {
        await withDefaultsAsync { defaults in
            let controller = make(defaults: defaults)
            controller.preferences.setPort(freePort(), for: .rpc)
            controller.start()
            controller.preferences.rpcEnabled = true
            await waitUntil { isListening(controller.rpcStatus) }
            #expect(controller.token != nil)
            guard case .listening(let urls) = controller.rpcStatus else { Issue.record("not listening"); return }
            #expect(urls == ["http://127.0.0.1:\(controller.preferences.rpcPort)/v1/status"])
            #expect(controller.mcpStatus == .off)
            controller.stop()
            #expect(controller.rpcStatus == .off)
        }
    }

    @Test func aFailedKeychainStartsNothing() async {
        await withDefaultsAsync { defaults in
            let store = FlakySecureStore()
            store.failWrites = true
            let controller = make(defaults: defaults, store: store)
            controller.preferences.rpcEnabled = true
            controller.start()
            await waitUntil { controller.rpcStatus == .keychainUnavailable }
            #expect(controller.rpcStatus == .keychainUnavailable)
            #expect(controller.token == nil)
            controller.stop()
        }
    }

    @Test func rapidPortChangesEndOnTheLastOne() async {
        await withDefaultsAsync { defaults in
            let controller = make(defaults: defaults)
            controller.start()
            controller.preferences.rpcEnabled = true
            await waitUntil { isListening(controller.rpcStatus) }
            var last = 0
            for _ in 0..<5 {
                last = freePort()
                controller.preferences.setPort(last, for: .rpc)
            }
            await waitUntil {
                if case .listening(let urls) = controller.rpcStatus { return urls.first?.contains(":\(last)/") == true }
                return false
            }
            guard case .listening(let urls) = controller.rpcStatus else { Issue.record("not listening"); return }
            #expect(urls.first == "http://127.0.0.1:\(last)/v1/status")
            controller.stop()
        }
    }

    /// Switching between a network and this Mac only keeps the port: the new listener must wait for
    /// the old one to release it instead of failing with "address in use".
    @Test func switchingNetworksOnTheSamePortNeverFails() async {
        await withDefaultsAsync { defaults in
            let controller = make(defaults: defaults, interfaces: {
                [ServiceAddresses.Interface(name: "en0", address: "192.168.1.20", isUp: true, isIPv4: true)]
            })
            let port = freePort()
            controller.preferences.setPort(port, for: .rpc)
            controller.start()
            controller.preferences.rpcEnabled = true
            await waitUntil { isListening(controller.rpcStatus) }
            for _ in 0..<3 {
                controller.preferences.listenAddress = ServiceAddresses.lan
                controller.preferences.listenAddress = ServiceAddresses.loopback
                controller.preferences.listenAddress = ServiceAddresses.lan
                await waitUntil { controller.rpcStatus == .listening(["http://192.168.1.20:\(port)/v1/status"]) }
                #expect(controller.rpcStatus == .listening(["http://192.168.1.20:\(port)/v1/status"]))
                controller.preferences.listenAddress = ServiceAddresses.loopback
                await waitUntil { controller.rpcStatus == .listening(["http://127.0.0.1:\(port)/v1/status"]) }
                #expect(controller.rpcStatus == .listening(["http://127.0.0.1:\(port)/v1/status"]))
            }
            #expect(defaults.string(forKey: ServicePreferences.Keys.listenAddress) == ServiceAddresses.loopback)
            controller.stop()
        }
    }

    /// The reported bug (2026-12-08): regenerating restarted both listeners and one lost the race for
    /// its port. Now the listeners stay up and only the token they check changes.
    @Test func regeneratingSwapsTheTokenWithoutRestarting() async throws {
        try await withDefaultsAsync { defaults in
            let controller = make(defaults: defaults)
            let rpcPort = freePort()
            controller.preferences.setPort(rpcPort, for: .rpc)
            controller.preferences.setPort(rpcPort + 1, for: .mcp)
            controller.start()
            controller.preferences.rpcEnabled = true
            controller.preferences.mcpEnabled = true
            await waitUntil { isListening(controller.rpcStatus) && isListening(controller.mcpStatus) }
            let original = try #require(controller.token)
            #expect(try await status(rpcPort, token: original) == 200)
            for _ in 0..<3 { await controller.regenerateToken() }
            let fresh = try #require(controller.token)
            #expect(fresh != original)
            #expect(isListening(controller.rpcStatus) && isListening(controller.mcpStatus))
            #expect(try await status(rpcPort, token: original) == 401)
            #expect(try await status(rpcPort, token: fresh) == 200)
            controller.stop()
        }
    }

    func status(_ port: Int, token: String) async throws -> Int {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/status")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? -1
    }
}

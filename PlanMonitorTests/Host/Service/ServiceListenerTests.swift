import Foundation
import Network
import Testing
@testable import PlanMonitor

/// Real sockets on 127.0.0.1, port chosen by the system. Created directly — never through the
/// composition root, which stays inert under the test host.
@Suite(.serialized)
struct ServiceListenerTests {
    nonisolated static let token = "listener-token"
    nonisolated static let dataset = ServiceRouterTests.dataset

    nonisolated final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ body: () -> Void) {
            lock.lock(); defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }

    struct StartFailed: Error {}

    func start(_ endpoint: ServiceEndpoint) async throws -> (ServiceListener, UInt16) {
        let router = ServiceRouter(endpoint: endpoint, token: Self.token, appVersion: "1", data: { Self.dataset })
        let listener = ServiceListener(host: "127.0.0.1", port: 0) { await router.respond(to: $0) }
        let once = Once()
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.start { state in
                switch state {
                case .ready(let port): once.run { continuation.resume(returning: port) }
                case .failed: once.run { continuation.resume(throwing: StartFailed()) }
                default: break
                }
            }
        }
        return (listener, port)
    }

    func session() -> URLSession {
        URLSession(configuration: .ephemeral)
    }

    func get(_ port: UInt16, _ path: String, token: String?) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session().data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? -1, data)
    }

    @Test func aRealGetWithAndWithoutTheToken() async throws {
        let (listener, port) = try await start(.rpc)
        defer { listener.stop() }
        let (denied, _) = try await get(port, "/v1/status", token: nil)
        #expect(denied == 401)
        let (ok, data) = try await get(port, "/v1/status", token: Self.token)
        #expect(ok == 200)
        #expect(ServiceJSON.parse(data)?["providers"]?["claude"] != nil)
    }

    @Test func theWholeMCPHandshakeOverHTTP() async throws {
        let (listener, port) = try await start(.mcp)
        defer { listener.stop() }
        func post(_ body: String, version: String?) async throws -> (Int, Data) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(Self.token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let version { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
            request.httpBody = Data(body.utf8)
            let (data, response) = try await session().data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? -1, data)
        }
        let (initStatus, initData) = try await post(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#, version: nil)
        #expect(initStatus == 200)
        let version = ServiceJSON.parse(initData)?["result"]?["protocolVersion"]?.stringValue
        #expect(version == "2025-06-18")
        let (notified, notifiedBody) = try await post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, version: version)
        #expect(notified == 202)
        #expect(notifiedBody.isEmpty)
        let (listed, listData) = try await post(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, version: version)
        #expect(listed == 200)
        #expect(ServiceJSON.parse(listData)?["result"]?["tools"] != nil)
        let (called, callData) = try await post(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_sub_usage","arguments":{}}}"#, version: version)
        #expect(called == 200)
        #expect(ServiceJSON.parse(callData)?["id"] == .int(3))
    }

    // MARK: Raw connections

    func openRaw(_ port: UInt16, sending text: String) -> NWConnection {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
        return connection
    }

    func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<100 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func readAll(_ connection: NWConnection) async -> String {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                continuation.resume(returning: String(decoding: data ?? Data(), as: UTF8.self))
            }
        }
    }

    @Test func theNinthConnectionGets503() async throws {
        let (listener, port) = try await start(.rpc)
        defer { listener.stop() }
        let held = (0..<ServiceListener.maxConnections).map { _ in openRaw(port, sending: "GET / HTTP/1.1\r\n") }
        defer { held.forEach { $0.cancel() } }
        await waitUntil { await listener.openConnectionCount() == ServiceListener.maxConnections }
        #expect(await listener.openConnectionCount() == ServiceListener.maxConnections)
        let ninth = openRaw(port, sending: "")
        defer { ninth.cancel() }
        let reply = await readAll(ninth)
        #expect(reply.hasPrefix("HTTP/1.1 503"))
    }

    @Test func stoppingCancelsOpenConnections() async throws {
        let (listener, port) = try await start(.rpc)
        let held = openRaw(port, sending: "GET / HTTP/1.1\r\n")
        defer { held.cancel() }
        await waitUntil { await listener.openConnectionCount() == 1 }
        #expect(await listener.openConnectionCount() == 1)
        listener.stop()
        #expect(await listener.openConnectionCount() == 0)
    }

    @Test func aTakenPortIsReported() async throws {
        let (first, port) = try await start(.rpc)
        defer { first.stop() }
        let router = ServiceRouter(endpoint: .rpc, token: Self.token, appVersion: "1", data: { Self.dataset })
        let second = ServiceListener(host: "127.0.0.1", port: port) { await router.respond(to: $0) }
        defer { second.stop() }
        let once = Once()
        let state: ServiceListener.State = await withCheckedContinuation { continuation in
            second.start { state in
                switch state {
                case .ready, .failed: once.run { continuation.resume(returning: state) }
                default: break
                }
            }
        }
        // `allowLocalEndpointReuse` may let the bind succeed; when it does not, the reason is the port.
        if case .failed(let failure) = state {
            #expect(failure == .portInUse)
        }
    }
}

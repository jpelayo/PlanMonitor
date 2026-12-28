import Foundation
import Testing
@testable import PlanMonitor

/// Holds every request of one test (`X-Test-Case`) until the test opens the gate, so a poll is
/// certainly still running when the Refresh comes, however busy the machine is.
private final class GatedStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: [String: [@Sendable () -> Void]] = [:]
    nonisolated(unsafe) private static var open: Set<String> = []

    static func isHolding(_ token: String) -> Bool {
        lock.withLock { !(held[token] ?? []).isEmpty }
    }

    /// Answers what is held, and everything after it at once.
    static func openGate(_ token: String) {
        let answers = lock.withLock {
            open.insert(token)
            return held.removeValue(forKey: token) ?? []
        }
        answers.forEach { $0() }
    }

    static func session(_ token: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GatedStubProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Case": token]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "X-Test-Case") ?? ""
        let isOpen = Self.lock.withLock {
            if Self.open.contains(token) { return true }
            Self.held[token, default: []].append { [self] in answer() }
            return false
        }
        if isOpen { answer() }
    }

    private func answer() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

/// A Refresh pressed while an automatic poll is running used to return at once, before any answer.
/// Now it returns only once there is one.
@Suite("Refresh during an automatic poll")
struct WebPollerRefreshTests {
    /// With the automatic poll held at the gate: the Refresh must not have returned before it opens,
    /// and must have an answer when it does.
    private func check(_ token: String, answers: Counter, refresh: @escaping @Sendable () async -> Void) async {
        #expect(await waitUntil(timeout: .seconds(20)) { GatedStubProtocol.isHolding(token) })
        #expect(answers.value == 0)
        let returned = Counter()
        let refreshed = Task {
            await refresh()
            returned.add()
            return answers.value
        }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(returned.value == 0)
        GatedStubProtocol.openGate(token)
        #expect(await refreshed.value >= 1)
    }

    @Test func miniMaxWaitsForItsAnswer() async {
        let client = MiniMaxAPIClient(session: GatedStubProtocol.session("gate-minimax"))
        await client.setCredential("sk-cp-not-a-real-secret")
        let poller = MiniMaxPollingService(apiClient: client)
        let answers = Counter()
        await poller.setCallbacks(onUpdate: { _, _ in answers.add() }, onError: { _ in answers.add() })
        await poller.start()
        await check("gate-minimax", answers: answers) { await poller.refreshNow() }
        await poller.stop()
    }

    @Test func openCodeWaitsForItsAnswer() async {
        let client = OpenCodeAPIClient(session: GatedStubProtocol.session("gate-opencode"))
        await client.setCredential("oc-not-a-real-secret")
        let poller = OpenCodePollingService(apiClient: client)
        let answers = Counter()
        await poller.setCallbacks(onUpdate: { _ in answers.add() }, onError: { _ in answers.add() })
        await poller.start()
        await check("gate-opencode", answers: answers) { await poller.refreshNow() }
        await poller.stop()
    }

    @Test func openRouterWaitsForItsAnswer() async {
        let client = OpenRouterAPIClient(session: GatedStubProtocol.session("gate-openrouter"))
        await client.setCredential("sk-or-not-a-real-secret")
        let poller = OpenRouterBudgetPollingService(apiClient: client)
        let answers = Counter()
        await poller.setCallbacks(onUpdate: { _ in answers.add() }, onError: { _ in answers.add() })
        await poller.start()
        await check("gate-openrouter", answers: answers) { await poller.refreshNow() }
        await poller.stop()
    }
}

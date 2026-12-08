import Foundation
import Testing
@testable import PlanMonitor

struct ServiceRouterTests {
    nonisolated static let token = "test-token-123"
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    nonisolated static let dataset = ServiceDataset(
        reports: [
            ServiceProviderReport(
                id: "claude", state: .connected,
                windows: [ServiceWindow(id: "7d", used: 40, resetsAt: now.addingTimeInterval(3.5 * 86_400), duration: 7 * 86_400, marker: true)]
            ),
        ],
        known: ProviderID.allCases.map(\.rawValue),
        now: now
    )

    func router(_ endpoint: ServiceEndpoint) -> ServiceRouter {
        ServiceRouter(endpoint: endpoint, token: Self.token, appVersion: "9.9 (99)", data: { Self.dataset })
    }

    func request(
        _ method: String, _ path: String, token: String? = ServiceRouterTests.token,
        headers: [(String, String)] = [], body: String = ""
    ) -> ServiceHTTPRequest {
        var all = headers.map { (name: $0.0.lowercased(), value: $0.1) }
        if let token { all.append((name: "authorization", value: "Bearer \(token)")) }
        return ServiceHTTPRequest(method: method, path: path, version: "HTTP/1.1", headers: all, body: Data(body.utf8))
    }

    func body(_ response: ServiceHTTPResponse) -> ServiceJSON? {
        ServiceJSON.parse(response.body)
    }

    // MARK: Gate

    @Test func noTokenOrAWrongOneIs401() async {
        let missing = await router(.rpc).respond(to: request("GET", "/v1/status", token: nil))
        #expect(missing.status == 401)
        #expect(missing.header("WWW-Authenticate") == "Bearer")
        #expect(await router(.rpc).respond(to: request("GET", "/v1/status", token: "nope")).status == 401)
        #expect(await router(.mcp).respond(to: request("POST", "/mcp", token: "test-token-12")).status == 401)
    }

    @Test func unknownPathsAre401BeforeTheyAre404() async {
        #expect(await router(.rpc).respond(to: request("GET", "/secret", token: nil)).status == 401)
    }

    @Test func anyOriginIsRefusedEvenNull() async {
        #expect(await router(.rpc).respond(to: request("GET", "/v1/status", headers: [("Origin", "null")])).status == 403)
        #expect(await router(.mcp).respond(to: request("POST", "/mcp", headers: [("Origin", "https://evil.example")])).status == 403)
    }

    @Test func constantTimeCompareStillCompares() {
        #expect(ServiceRouter.constantTimeEqual("abc", "abc"))
        #expect(!ServiceRouter.constantTimeEqual("abc", "abd"))
        #expect(!ServiceRouter.constantTimeEqual("abc", "abcd"))
        #expect(!ServiceRouter.constantTimeEqual("", "a"))
    }

    // MARK: RPC

    @Test func statusAnswersWithTheCompactJSON() async {
        let response = await router(.rpc).respond(to: request("GET", "/v1/status"))
        #expect(response.status == 200)
        #expect(response.header("Content-Type") == "application/json")
        #expect(body(response)?["providers"]?["claude"]?["state"] == .string("connected"))
        #expect(body(response)?["rank"] != nil)
    }

    @Test func oneProviderDisabledAndUnknownAreTold() async {
        let one = await router(.rpc).respond(to: request("GET", "/v1/status/claude"))
        #expect(one.status == 200)
        #expect(body(one)?["providers"]?["claude"] != nil)

        let disabled = await router(.rpc).respond(to: request("GET", "/v1/status/grok"))
        #expect(disabled.status == 404)
        #expect(body(disabled)?["error"] == .string("disabled"))

        let unknown = await router(.rpc).respond(to: request("GET", "/v1/status/nope"))
        #expect(unknown.status == 404)
        #expect(body(unknown)?["error"] == .string("unknown"))
    }

    @Test func onlyGetAndHeadReachRPC() async {
        let post = await router(.rpc).respond(to: request("POST", "/v1/status"))
        #expect(post.status == 405)
        #expect(post.header("Allow") == "GET, HEAD")
        #expect(await router(.rpc).respond(to: request("HEAD", "/v1/status")).status == 200)
        #expect(await router(.rpc).respond(to: request("GET", "/v2/status")).status == 404)
    }

    // MARK: MCP

    func mcp(_ body: String, version: String? = "2025-06-18") async -> ServiceHTTPResponse {
        var headers: [(String, String)] = [("Accept", "application/json, text/event-stream"), ("Content-Type", "application/json")]
        if let version { headers.append(("MCP-Protocol-Version", version)) }
        return await router(.mcp).respond(to: request("POST", "/mcp", headers: headers, body: body))
    }

    @Test func initializeNegotiatesTheVersion() async {
        let supported = body(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#, version: nil))
        #expect(supported?["result"]?["protocolVersion"] == .string("2025-03-26"))
        #expect(supported?["result"]?["serverInfo"]?["name"] == .string("PlanMonitor"))
        #expect(supported?["result"]?["capabilities"]?["tools"] != nil)

        let future = body(await mcp(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#, version: nil))
        #expect(future?["result"]?["protocolVersion"] == .string("2025-06-18"))
    }

    @Test func aMissingVersionHeaderIsAssumedAndAnUnknownOneIs400() async {
        #expect(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, version: nil).status == 200)
        #expect(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, version: "1999-01-01").status == 400)
    }

    @Test func notificationsGetAnEmpty202() async {
        let response = await mcp(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(response.status == 202)
        #expect(response.body.isEmpty)
    }

    @Test func theIdComesBackWithItsType() async {
        #expect(body(await mcp(#"{"jsonrpc":"2.0","id":42,"method":"ping"}"#))?["id"] == .int(42))
        #expect(body(await mcp(#"{"jsonrpc":"2.0","id":"abc","method":"ping"}"#))?["id"] == .string("abc"))
    }

    @Test func toolsAreListed() async {
        let tools = body(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))?["result"]?["tools"]
        guard case .array(let list) = tools else { Issue.record("no tools"); return }
        #expect(list.compactMap { $0["name"]?.stringValue } == ["get_usage", "list_providers"])
    }

    func toolText(_ response: ServiceHTTPResponse) -> ServiceJSON? {
        guard case .array(let content) = body(response)?["result"]?["content"],
              let text = content.first?["text"]?.stringValue else { return nil }
        return ServiceJSON.parse(Data(text.utf8))
    }

    @Test func getUsageAnswersAllOrOne() async {
        let all = toolText(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_usage","arguments":{}}}"#))
        #expect(all?["rank"] != nil)

        let one = toolText(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_usage","arguments":{"provider":"claude"}}}"#))
        #expect(one?["providers"]?["claude"] != nil)

        let disabledResponse = await mcp(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_usage","arguments":{"provider":"grok"}}}"#)
        #expect(body(disabledResponse)?["result"]?["isError"] == .bool(true))
        #expect(toolText(disabledResponse)?["error"] == .string("disabled"))
    }

    @Test func badCallsGetJSONRPCErrors() async {
        #expect(body(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"nope"}"#))?["error"]?["code"] == .int(-32601))
        #expect(body(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{}}"#))?["error"]?["code"] == .int(-32602))
        #expect(body(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_usage","arguments":{"provider":7}}}"#))?["error"]?["code"] == .int(-32602))
        #expect(body(await mcp(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nope"}}"#))?["error"]?["code"] == .int(-32602))
        let garbage = await mcp("{not json")
        #expect(garbage.status == 400)
        #expect(body(garbage)?["error"]?["code"] == .int(-32700))
        #expect(body(await mcp("[]"))?["error"]?["code"] == .int(-32600))
    }

    @Test func mcpOnlyTakesPost() async {
        let get = await router(.mcp).respond(to: request("GET", "/mcp"))
        #expect(get.status == 405)
        #expect(get.header("Allow") == "POST")
        #expect(await router(.mcp).respond(to: request("POST", "/v1/status")).status == 404)
    }
}

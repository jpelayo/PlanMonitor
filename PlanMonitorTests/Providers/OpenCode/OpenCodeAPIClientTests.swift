import Foundation
import Testing
@testable import PlanMonitor

/// One isolated client and request log per test, on the shared `StubURLProtocol`.
private struct OpenCodeTestClient {
    let token: String
    let client: OpenCodeAPIClient
    let session: URLSession

    init(_ token: String, status: Int = 200, json: String = OpenCodeFixtures.billing, headers: [String: String] = [:]) {
        self.token = token
        StubURLProtocol.setStub(.init(status: status, body: Data(json.utf8), headers: headers), for: token)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Case": token]
        self.session = URLSession(configuration: config)
        self.client = OpenCodeAPIClient(session: session)
    }

    var recorded: [URLRequest] { StubURLProtocol.requests(for: token) }
}

@Suite("OpenCode API client")
struct OpenCodeAPIClientTests {

    // MARK: - Decoding

    @Test func theCapturedBalanceDecodesToDollars() async throws {
        let stub = OpenCodeTestClient("opencode-billing")
        let balance = try #require(try await stub.client.fetchBalance(credential: OpenCodeFixtures.testKey))

        #expect(balance.balance == OpenCodeFixtures.decimal("29.61"))
        #expect(balance.available == OpenCodeFixtures.decimal("29.61"))
        #expect(balance.creditLimit == nil)
        #expect(balance.billingMode == "prepaid")
        #expect(balance.spendable == OpenCodeFixtures.decimal("29.61"))
        #expect(!balance.isExhausted)
    }

    /// Under a credit limit the balance goes negative; what can be spent is `available`.
    @Test func aCreditLimitSpendsWhatIsAvailable() throws {
        let balance = try #require(try OpenCodeFixtures.balance(OpenCodeFixtures.billingCreditLimit))
        #expect(balance.balance == OpenCodeFixtures.decimal("-12.5"))
        #expect(balance.creditLimit == OpenCodeFixtures.decimal("100"))
        #expect(balance.spendable == OpenCodeFixtures.decimal("87.5"))
        #expect(!balance.isExhausted)
    }

    @Test func plainNumbersAreAcceptedToo() throws {
        let json = #"{"balanceMicroCents":2961000000,"availableMicroCents":2961000000}"#
        let balance = try #require(try OpenCodeFixtures.balance(json))
        #expect(balance.balance == OpenCodeFixtures.decimal("29.61"))
    }

    /// No balance figure is no balance, never $0.
    @Test func aBodyWithoutABalanceIsAPayloadError() async {
        let stub = OpenCodeTestClient("opencode-malformed", json: #"{"billingMode":"prepaid"}"#)
        do {
            _ = try await stub.client.fetchBalance(credential: OpenCodeFixtures.testKey)
            Issue.record("expected a payload error")
        } catch OpenCodeAPIError.invalidPayload {
            // expected
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    // MARK: - The request

    /// A key with Billing › Write could change settings, so only GET is ever sent — and the key
    /// travels in the header alone, never in the URL.
    @Test func itSendsOneGetToTheBillingEndpointWithABearerKey() async throws {
        let stub = OpenCodeTestClient("opencode-request")
        _ = try await stub.client.fetchBalance(credential: OpenCodeFixtures.testKey)

        let request = try #require(stub.recorded.first)
        #expect(stub.recorded.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://opencode.ai/console/api/billing/status")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(OpenCodeFixtures.testKey)")
        #expect(request.url?.absoluteString.contains(OpenCodeFixtures.testKey) == false)
    }

    @Test func theStoredCredentialIsUsedWithoutAnOverride() async throws {
        let stub = OpenCodeTestClient("opencode-stored")
        await stub.client.setCredential(OpenCodeFixtures.testKey)
        _ = try await stub.client.fetchBalance()

        #expect(stub.recorded.first?.value(forHTTPHeaderField: "Authorization") == "Bearer \(OpenCodeFixtures.testKey)")
    }

    @Test func noCredentialSendsNothing() async {
        let stub = OpenCodeTestClient("opencode-none")
        await #expect(throws: OpenCodeAPIError.noCredential) {
            try await stub.client.fetchBalance()
        }
        #expect(stub.recorded.isEmpty)
    }

    // MARK: - Errors

    @Test func statusCodesMapToErrors() async {
        let cases: [(Int, [String: String], OpenCodeAPIError)] = [
            (401, [:], .unauthorized),
            (429, ["Retry-After": "30"], .rateLimited(retryAfter: 30)),
            (500, [:], .invalidResponse(endpoint: OpenCodeAPIClient.billingPath, statusCode: 500))
        ]
        for (status, headers, expected) in cases {
            let stub = OpenCodeTestClient("opencode-status-\(status)", status: status, json: "{}", headers: headers)
            await #expect(throws: expected) {
                try await stub.client.fetchBalance(credential: OpenCodeFixtures.testKey)
            }
        }
    }

    /// A workspace key (403 even with Full access, probed 2026-12-07) or a missing route is "no
    /// balance here" — never an error that could blank the Go half.
    @Test func aBalanceThatCannotBeReadIsNil() async throws {
        let forbidden = OpenCodeTestClient("opencode-billing-403", status: 403, json: #"{"_tag":"Forbidden"}"#)
        #expect(try await forbidden.client.fetchBalance(credential: OpenCodeFixtures.testKey) == nil)

        let missing = OpenCodeTestClient("opencode-billing-404", status: 404, json: "{}")
        #expect(try await missing.client.fetchBalance(credential: OpenCodeFixtures.testKey) == nil)
    }

    /// Only a refusal of the key itself is definitive; everything else backs off and keeps the
    /// cached figures.
    @Test func onlyKeyRefusalsAreDefinitive() {
        #expect(!OpenCodeAPIError.unauthorized.isTransient)
        #expect(!OpenCodeAPIError.missingScope.isTransient)
        #expect(!OpenCodeAPIError.noCredential.isTransient)
        #expect(OpenCodeAPIError.rateLimited(retryAfter: nil).isTransient)
        #expect(OpenCodeAPIError.network("offline").isTransient)
        #expect(OpenCodeAPIError.invalidResponse(endpoint: "/", statusCode: 404).isTransient)
        #expect(OpenCodeAPIError.invalidPayload(endpoint: "/", reason: "shape").isTransient)
    }

    // MARK: - Go usage

    @Test func goUsageIsOneGetToTheInferenceBackend() async throws {
        let stub = OpenCodeTestClient("opencode-go", json: OpenCodeFixtures.goUsage)
        let go = try await stub.client.fetchGoUsage(credential: OpenCodeFixtures.testKey)

        #expect(go?.weekly?.resetsAt == OpenCodeFixtures.utc("2026-10-26T00:00:00Z"))
        let request = try #require(stub.recorded.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://opencode.ai/inference/go/v1/usage")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(OpenCodeFixtures.testKey)")
    }

    /// A key without Usage, or a workspace without Go, is "no Go here" — never an error that could
    /// blank the balance half.
    @Test func goUsageThatCannotBeReadIsNil() async throws {
        let forbidden = OpenCodeTestClient("opencode-go-403", status: 403, json: #"{"_tag":"Forbidden"}"#)
        #expect(try await forbidden.client.fetchGoUsage(credential: OpenCodeFixtures.testKey) == nil)

        let missing = OpenCodeTestClient("opencode-go-404", status: 404, json: "{}")
        #expect(try await missing.client.fetchGoUsage(credential: OpenCodeFixtures.testKey) == nil)
    }

    @Test func aRefusedKeyIsStillAnErrorOnGoUsage() async {
        let stub = OpenCodeTestClient("opencode-go-401", status: 401, json: "{}")
        await #expect(throws: OpenCodeAPIError.unauthorized) {
            try await stub.client.fetchGoUsage(credential: OpenCodeFixtures.testKey)
        }
    }

}

import Foundation
@testable import PlanMonitor

/// Console API payloads, verbatim apart from figures:
///
/// - `billing`: `GET /console/api/billing/status` on the live account, 2026-12-07, with the
///   amounts replaced — $29.61 prepaid, no credit limit.
/// - `goUsage`: `GET /inference/go/v1/usage` on the live account, 2026-10-22.
///
/// No real key appears anywhere in the tests; `testKey` has the shape and nothing else.
enum OpenCodeFixtures {
    static let testKey = "oc_sk_0123456789ab_not-a-real-secret"

    static let billing = #"""
    {"billingMode":"prepaid","mode":"pay-as-you-go","balanceMicroCents":"2961000000","creditLimitMicroCents":null,"availableMicroCents":"2961000000","canPurchaseCredits":true,"canEnableAutoRecharge":true}
    """#

    /// An invoiced workspace drawing on a credit limit: the balance is spent below zero.
    static let billingCreditLimit = #"""
    {"billingMode":"invoiced","mode":"pay-as-you-go","balanceMicroCents":"-1250000000","creditLimitMicroCents":"10000000000","availableMicroCents":"8750000000","canPurchaseCredits":false,"canEnableAutoRecharge":false}
    """#

    /// `GET /inference/go/v1/usage` on the live account, 2026-10-22, verbatim.
    static let goUsage = #"""
    {"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-10-22T22:29:03.000Z"},"weekly":{"status":"ok","percent":0,"resetsAt":"2026-10-26T00:00:00.000Z"},"monthly":{"status":"ok","percent":0,"resetsAt":"2026-11-22T16:42:21.000Z"}}}
    """#

    /// The same shape mid-cycle, with the 5-hour window rate-limited.
    static let goUsageLimited = #"""
    {"usage":{"rolling":{"status":"rate-limited","percent":100,"resetsAt":"2026-10-22T22:29:03.000Z"},"weekly":{"status":"ok","percent":61,"resetsAt":"2026-10-26T00:00:00.000Z"},"monthly":{"status":"ok","percent":24,"resetsAt":"2026-11-22T16:42:21.000Z"}}}
    """#

    static func go(_ json: String) throws -> OpenCodeGoUsage? {
        try JSONDecoder().decode(OpenCodeGoUsageResponse.self, from: Data(json.utf8)).goUsage
    }

    static func balance(_ json: String) throws -> OpenCodeBalance? {
        try JSONDecoder().decode(OpenCodeBillingStatusDTO.self, from: Data(json.utf8)).balance
    }

    /// A prepaid balance of `dollars`.
    static func prepaid(_ dollars: String) -> OpenCodeBalance {
        OpenCodeBalance(balance: decimal(dollars), available: decimal(dollars), creditLimit: nil, billingMode: "prepaid")
    }

    static func decimal(_ string: String) -> Decimal {
        Decimal(string: string, locale: Locale(identifier: "en_US_POSIX"))!
    }

    static func utc(_ string: String) -> Date {
        OpenCodeGoUsageResponse.date(from: string)!
    }
}

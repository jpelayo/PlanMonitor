import Foundation

/// `GET https://opencode.ai/console/api/billing/status`, probed 2026-12-07 (OpenCode issue #10448):
///
///     {"billingMode":"prepaid","mode":"pay-as-you-go","balanceMicroCents":"2960763852",
///      "creditLimitMicroCents":null,"availableMicroCents":"2960763852",
///      "canPurchaseCredits":true,"canEnableAutoRecharge":true}
///
/// Only a **personal** key of an owner or admin reads it; workspace (service-account) keys get 403
/// even with Full access. Amounts are microcents in decimal strings, numbers accepted too.
nonisolated struct OpenCodeBillingStatusDTO: Decodable, Sendable {
    let billingMode: String?
    let balanceMicroCents: String?
    let availableMicroCents: String?
    let creditLimitMicroCents: String?

    private enum CodingKeys: String, CodingKey {
        case billingMode, balanceMicroCents, availableMicroCents, creditLimitMicroCents
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        billingMode = try? container.decodeIfPresent(String.self, forKey: .billingMode)
        balanceMicroCents = Self.microCents(container, .balanceMicroCents)
        availableMicroCents = Self.microCents(container, .availableMicroCents)
        creditLimitMicroCents = Self.microCents(container, .creditLimitMicroCents)
    }

    /// A string as sent, or a JSON number written back as its digits.
    private static func microCents(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        if let string = try? container.decodeIfPresent(String.self, forKey: key) { return string }
        if let number = try? container.decodeIfPresent(Decimal.self, forKey: key) {
            return NSDecimalNumber(decimal: number).description(withLocale: Locale(identifier: "en_US_POSIX"))
        }
        return nil
    }

    /// `nil` when the balance itself is missing or not a number: a balance is never invented.
    var balance: OpenCodeBalance? {
        guard let balance = OpenCodeMoney.dollars(fromMicroCents: balanceMicroCents) else { return nil }
        return OpenCodeBalance(
            balance: balance,
            available: OpenCodeMoney.dollars(fromMicroCents: availableMicroCents),
            creditLimit: OpenCodeMoney.dollars(fromMicroCents: creditLimitMicroCents),
            billingMode: billingMode
        )
    }
}

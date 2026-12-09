enum OpenAIBilling {
    private static let exhaustedCodes: Set<String> = [
        "credit_balance_exhausted", "organization_spend_limit_exceeded", "project_spend_limit_exceeded",
        "api_key_spend_limit_exceeded", "organization_usage_limit_exceeded", "insufficient_quota",
        "billing_hard_limit_reached",
    ]

    static func isExhausted(code: String?, type: String?) -> Bool {
        [code, type].contains { $0.map(exhaustedCodes.contains) ?? false }
    }
}

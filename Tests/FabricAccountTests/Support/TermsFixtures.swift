import FabricAPI
import FabricJSON

/// `m.login.terms` parameters for the UIA scenarios: one well-formed policy, and one whose policy has no `version`,
/// which the spec's schema requires (`m.login.terms_params.yaml`).
enum TermsFixtures {
    /// Challenge parameters with one well-formed policy in English and French.
    static func validParams() throws -> UIAParams {
        try params(
            """
            {"m.login.terms":{"policies":{"privacy_policy":{"version":"1.2","en":{"name":"Privacy Policy","url":"https://example.org/privacy-en"},"fr":{"name":"Politique","url":"https://example.org/privacy-fr"}}}}}
            """)
    }

    /// The policies `validParams` lists.
    static func validPolicies() throws -> [TermsPolicy] {
        [
            try TermsPolicy(
                id: "privacy_policy", version: "1.2",
                translations: [
                    try TermsTranslation(language: "en", name: "Privacy Policy", url: "https://example.org/privacy-en"),
                    try TermsTranslation(language: "fr", name: "Politique", url: "https://example.org/privacy-fr"),
                ])
        ]
    }

    /// Challenge parameters whose `policies` object is empty: valid, with nothing to show or accept.
    static func emptyParams() throws -> UIAParams {
        try params("{\"m.login.terms\":{\"policies\":{}}}")
    }

    /// Challenge parameters whose terms object has no `policies` key.
    static func policylessParams() throws -> UIAParams {
        try params("{\"m.login.terms\":{}}")
    }

    /// Challenge parameters whose only policy has no `version`.
    static func versionlessParams() throws -> UIAParams {
        try params("{\"m.login.terms\":{\"policies\":{\"tos\":{\"en\":{\"name\":\"Terms\",\"url\":\"https://example.org/tos\"}}}}}")
    }

    /// The problem `versionlessParams` gives.
    static let versionlessProblem = UIAParametersProblem.terms(.policy(id: "tos", .versionMissing))

    /// Parameters from JSON text.
    private static func params(_ text: String) throws -> UIAParams {
        try UIAParams(json: try JSONDocument.parse(Array(text.utf8)).root)
    }
}

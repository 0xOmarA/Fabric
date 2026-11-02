import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The `m.login.terms` parameters (`m.login.terms_params.yaml`): read whole or refused with a typed problem, never
/// with entries dropped, and the translation shown in the user's languages.
struct TermsParametersTests {
    /// The context of the scenarios.
    private static func context() throws -> UIAContext {
        UIAContext(homeserver: try HomeserverURL(validating: "https://matrix.example.org"), user: .user("alice"))
    }

    /// A registration challenge whose only flow is terms then dummy, with `termsParams` as the `m.login.terms`
    /// parameters (no `params` at all when it is `nil`).
    private static func termsChallenge(_ termsParams: String?) throws -> UIAChallenge {
        let params = termsParams.map { ",\"params\":{\"m.login.terms\":\($0)}" } ?? ""
        let text = "{\"session\":\"s1\",\"flows\":[{\"stages\":[\"m.login.terms\",\"m.login.dummy\"]}]\(params)}"
        return try UIAChallenge(json: try JSONDocument.parse(Array(text.utf8)).root)
    }

    /// Every invalid parameter the schema rules out stops registration with its own problem: the stage is never
    /// offered for acceptance, and a valid policy beside an invalid one does not hide the invalid one.
    @Test(arguments: InvalidTermsCase.all) func invalidTermsParametersStopRegistration(_ scenario: InvalidTermsCase) throws {
        // Arrange
        let challenge = try Self.termsChallenge(scenario.params)

        // Act
        let step = UIAPlanner.next(for: challenge, supported: .fabric, context: try Self.context())

        // Assert
        #expect(step == .invalidParameters(.terms(scenario.problem)))
    }

    /// A valid policy whose translations use `http` and `https` is offered with both translations, in the server's
    /// order.
    @Test func validPolicyKeepsEveryHTTPAndHTTPSTranslation() throws {
        // Arrange
        let challenge = try Self.termsChallenge(
            """
            {"policies":{"privacy":{"version":"2","en":{"name":"Privacy","url":"http://example.org/privacy-en"},"de":{"name":"Datenschutz","url":"https://example.org/privacy-de"}}}}
            """)

        // Act
        let step = UIAPlanner.next(for: challenge, supported: .fabric, context: try Self.context())

        // Assert
        guard case .acceptTerms(let policies) = step else {
            Issue.record("expected the terms stage, got \(step)")
            return
        }
        #expect(policies.map(\.id) == ["privacy"])
        #expect(policies.first?.version == "2")
        #expect(policies.first?.translations.map(\.language) == ["en", "de"])
        #expect(
            policies.first?.translations.map(\.url.absoluteString) == ["http://example.org/privacy-en", "https://example.org/privacy-de"])
    }

    /// An empty `policies` object is valid (the schema requires only the object): it reads as no policies, and the
    /// stage is submitted without asking, so no terms page is shown.
    @Test func emptyPoliciesAreValidAndSubmitTheStageWithoutAsking() throws {
        // Arrange
        let challenge = try Self.termsChallenge("{\"policies\":{}}")

        // Act
        let policies = Result { () throws(TermsParametersProblem) -> [TermsPolicy] in try challenge.params.termsPolicies() }
        let step = UIAPlanner.next(for: challenge, supported: .fabric, context: try Self.context())

        // Assert
        #expect(try policies.get().isEmpty)
        #expect(step == .submitTerms)
    }

    /// When the terms stage comes after another stage of the chosen flow, invalid terms stop the exchange before
    /// the user is asked for that earlier stage, and no other flow is chosen instead.
    @Test func invalidTermsStopBeforeAnEarlierStageIsAsked() throws {
        // Arrange
        let text = """
            {"session":"s1","flows":[{"stages":["m.login.registration_token","m.login.terms"]},{"stages":["m.login.dummy"]}],
             "params":{"m.login.terms":{"policies":{"tos":{"en":{"name":"Terms","url":"https://example.org/tos"}}}}}}
            """
        let challenge = try UIAChallenge(json: try JSONDocument.parse(Array(text.utf8)).root)

        // Act
        let step = UIAPlanner.next(for: challenge, supported: .fabric, context: try Self.context())

        // Assert
        #expect(step == .invalidParameters(.terms(.policy(id: "tos", .versionMissing))))
    }

    /// Terms the server already completed are not read again, so a later challenge without their parameters goes
    /// on to the next stage.
    @Test func completedTermsAreNotValidatedAgain() throws {
        // Arrange
        let text = "{\"session\":\"s1\",\"completed\":[\"m.login.terms\"],\"flows\":[{\"stages\":[\"m.login.terms\",\"m.login.dummy\"]}]}"
        let challenge = try UIAChallenge(json: try JSONDocument.parse(Array(text.utf8)).root)

        // Act
        let step = UIAPlanner.next(for: challenge, supported: .fabric, context: try Self.context())

        // Assert
        #expect(step == .submitDummy)
    }

    /// The translation follows the user's languages (DESIGN 3.22.12): an exact tag, then the bare language subtag
    /// (`de-CH` reads `de`), then another tag of the same language (`en-GB` reads `en_US`), then English, then the
    /// first code in sorted order, whatever order the server sent them in.
    @Test func termsTranslationFollowsPreferredLanguages() throws {
        // Arrange
        let english = try TermsTranslation(language: "en", name: "Terms", url: "https://example.org/en")
        let american = try TermsTranslation(language: "en_US", name: "Terms (US)", url: "https://example.org/en-us")
        let australian = try TermsTranslation(language: "en-AU", name: "Terms (AU)", url: "https://example.org/en-au")
        let german = try TermsTranslation(language: "de", name: "Bedingungen", url: "https://example.org/de")
        let swiss = try TermsTranslation(language: "de-CH", name: "Bedingungen (CH)", url: "https://example.org/de-ch")
        let french = try TermsTranslation(language: "fr", name: "Conditions", url: "https://example.org/fr")
        let spanish = try TermsTranslation(language: "es", name: "Condiciones", url: "https://example.org/es")
        let germanAndEnglish = try TermsPolicy(id: "tos", version: "1", translations: [german, english])
        let withSwiss = try TermsPolicy(id: "tos", version: "1", translations: [english, german, swiss])
        let noEnglish = try TermsPolicy(id: "tos", version: "1", translations: [spanish, german])
        let frenchFirst = try TermsPolicy(id: "tos", version: "1", translations: [english, french])
        let frenchAndAmerican = try TermsPolicy(id: "tos", version: "1", translations: [french, american])
        let americanAndEnglish = try TermsPolicy(id: "tos", version: "1", translations: [american, english])
        let twoRegions = try TermsPolicy(id: "tos", version: "1", translations: [american, australian, french])

        // Act
        let swissReader = germanAndEnglish.translation(preferring: ["de-CH"])
        let exactSwiss = withSwiss.translation(preferring: ["de_ch", "de"])
        let frenchReader = germanAndEnglish.translation(preferring: ["fr"])
        let noEnglishReader = noEnglish.translation(preferring: ["fr"])
        let secondChoice = frenchFirst.translation(preferring: ["ja", "fr-CA", "en"])
        let nobody = noEnglish.translation(preferring: [])
        let britishReader = frenchAndAmerican.translation(preferring: ["en-GB"])
        let britishWithBareEnglish = americanAndEnglish.translation(preferring: ["en-GB"])
        let britishAmongRegions = twoRegions.translation(preferring: ["en-GB"])
        let japaneseAmongRegions = twoRegions.translation(preferring: ["ja"])

        // Assert
        #expect(swissReader == german)
        #expect(exactSwiss == swiss)
        #expect(frenchReader == english)
        #expect(noEnglishReader == german)
        #expect(secondChoice == french)
        #expect(nobody == german)
        #expect(britishReader == american)
        #expect(britishWithBareEnglish == english)
        #expect(britishAmongRegions == australian)
        #expect(japaneseAmongRegions == australian)
    }

    /// A policy cannot be built without a translation, nor a translation with an address the spec does not allow.
    @Test func policyAndTranslationRefuseWhatCannotBeShown() {
        // Arrange
        let addresses = ["javascript:alert(1)", "ftp://x", "terms.html", "http:no-host", "https://example.org/tos"]

        // Act
        let policy = Result { () throws(TermsPolicyProblem) -> TermsPolicy in try TermsPolicy(id: "tos", version: "1", translations: []) }
        let translations = addresses.map { address in
            Result { () throws(TermsTranslationProblem) -> TermsTranslation in try TermsTranslation(language: "en", name: "Terms", url: address) }
        }

        // Assert
        #expect(throws: TermsPolicyProblem.noTranslation) { try policy.get() }
        #expect(translations.map { (try? $0.get()) == nil } == [true, true, true, true, false])
    }
}

/// One invalid `m.login.terms` parameter set and the problem it must give.
struct InvalidTermsCase: Sendable, CustomTestStringConvertible {
    /// What is wrong, for the test's name.
    let name: String
    /// The `m.login.terms` parameters as JSON text, or `nil` for a challenge without `params`.
    let params: String?
    /// The problem the planner must report.
    let problem: TermsParametersProblem

    /// The name shown in the test report.
    var testDescription: String { name }

    /// A well-formed English translation.
    private static let english = "\"en\":{\"name\":\"Terms\",\"url\":\"https://example.org/tos\"}"

    /// A policy `tos` of version 1 whose English translation has `url`.
    private static func policy(url: String) -> String {
        "{\"policies\":{\"tos\":{\"version\":\"1\",\"en\":{\"name\":\"Terms\",\"url\":\"\(url)\"}}}}"
    }

    /// Every case.
    static let all: [InvalidTermsCase] = [
        InvalidTermsCase(name: "no params", params: nil, problem: .parametersMissing),
        InvalidTermsCase(name: "params not an object", params: "\"terms\"", problem: .parametersMissing),
        InvalidTermsCase(name: "no policies", params: "{}", problem: .policiesMissing),
        InvalidTermsCase(name: "policies not an object", params: "{\"policies\":[]}", problem: .policiesMissing),
        InvalidTermsCase(name: "policy not an object", params: "{\"policies\":{\"tos\":\"v1\"}}", problem: .policy(id: "tos", .notAnObject)),
        InvalidTermsCase(
            name: "policy without version", params: "{\"policies\":{\"tos\":{\(english)}}}", problem: .policy(id: "tos", .versionMissing)),
        InvalidTermsCase(
            name: "version not a string", params: "{\"policies\":{\"tos\":{\"version\":1,\(english)}}}",
            problem: .policy(id: "tos", .versionMissing)),
        InvalidTermsCase(
            name: "policy without translation", params: "{\"policies\":{\"tos\":{\"version\":\"1\"}}}", problem: .policy(id: "tos", .noTranslation)),
        InvalidTermsCase(
            name: "translation not an object", params: "{\"policies\":{\"tos\":{\"version\":\"1\",\"en\":\"Terms\"}}}",
            problem: .policy(id: "tos", .translation(language: "en", .notAnObject))),
        InvalidTermsCase(
            name: "translation without name",
            params: "{\"policies\":{\"tos\":{\"version\":\"1\",\"en\":{\"url\":\"https://example.org/tos\"}}}}",
            problem: .policy(id: "tos", .translation(language: "en", .nameMissing))),
        InvalidTermsCase(
            name: "translation without url", params: "{\"policies\":{\"tos\":{\"version\":\"1\",\"en\":{\"name\":\"Terms\"}}}}",
            problem: .policy(id: "tos", .translation(language: "en", .urlMissing))),
        InvalidTermsCase(
            name: "javascript url", params: policy(url: "javascript:alert(1)"),
            problem: .policy(id: "tos", .translation(language: "en", .urlUnusable))),
        InvalidTermsCase(
            name: "ftp url", params: policy(url: "ftp://x"), problem: .policy(id: "tos", .translation(language: "en", .urlUnusable))),
        InvalidTermsCase(
            name: "relative url", params: policy(url: "terms.html"), problem: .policy(id: "tos", .translation(language: "en", .urlUnusable))),
        InvalidTermsCase(
            name: "valid translation beside one without name",
            params: "{\"policies\":{\"tos\":{\"version\":\"1\",\(english),\"fr\":{\"url\":\"https://example.org/fr\"}}}}",
            problem: .policy(id: "tos", .translation(language: "fr", .nameMissing))),
        InvalidTermsCase(
            name: "valid translation beside a javascript url",
            params: "{\"policies\":{\"tos\":{\"version\":\"1\",\(english),\"de\":{\"name\":\"Bedingungen\",\"url\":\"javascript:alert(1)\"}}}}",
            problem: .policy(id: "tos", .translation(language: "de", .urlUnusable))),
        InvalidTermsCase(
            name: "valid policy beside an invalid one",
            params: "{\"policies\":{\"privacy\":{\"version\":\"1\",\(english)},\"tos\":{\(english)}}}",
            problem: .policy(id: "tos", .versionMissing)),
    ]
}

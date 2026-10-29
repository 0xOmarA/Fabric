import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The pure parts of identity lookups and terms (identity-service-api.md "Association lookup", "Terms of service";
/// appendices "3PID Types"; ES 1.2.8, EI 1.37).
struct IdentityLookupHashingTests {
    /// The specification's three SHA-256 query vectors with the pepper `matrixrocks` come out exactly, and the clear-text
    /// query of `none` is `<address> <medium>` without the pepper.
    @Test func sha256LookupHashesMatchTheSpecVectors() throws {
        // Arrange
        let alice = try ThreePidAddress(email: "alice@example.com")
        let bob = try ThreePidAddress(email: "bob@example.com")
        let phone = try ThreePidAddress(phone: "18005552067")

        // Act
        let hashes = [alice, bob, phone].map { IdentityLookupHashing.sha256($0, pepper: "matrixrocks") }
        let plain = IdentityLookupHashing.query(alice, algorithm: .none, pepper: "matrixrocks")

        // Assert
        #expect(
            hashes == [
                "4kenr7N9drpCJ4AfalmlGQVsOn3o2RHjkADUpXJWZUc", "LJwSazmv46n0hlMlsb_iYxI0_HXEqy_yj6Jm636cdT8", "nlo35_T5fzSGZzJApqu8lgIudJvmOQtDaHtr-I4rU7I",
            ])
        #expect(plain == "alice@example.com email")
    }

    /// An email address is case-folded without a locale (`Strauß@Example.com` is `strauss@example.com`) and a phone number
    /// keeps its digits only, the leading `+` and separators dropped; text that is neither is refused.
    @Test func addressesAreCanonicalisedOrRefused() throws {
        // Arrange
        let emails = [" Strauß@Example.com ", "ALICE@EXAMPLE.ORG"]
        let phones = ["+1 (800) 555-2067", "44.7700.900000"]
        let bad = ["alice", "@example.org", "mailto:alice@example.org", "Alice <alice@example.org>", "a@b@c"]

        // Act
        let canonical = try emails.map { try ThreePidAddress(email: $0).address } + phones.map { try ThreePidAddress(phone: $0).address }
        let refusedEmails = bad.map { text in (try? ThreePidAddress(email: text)) == nil }
        let refusedPhones = ["+1", "12345678901234567", "0800 CALL ME"].map { text in (try? ThreePidAddress(phone: text)) == nil }

        // Assert
        #expect(canonical == ["strauss@example.com", "alice@example.org", "18005552067", "447700900000"])
        #expect(refusedEmails == Array(repeating: true, count: bad.count))
        #expect(refusedPhones == [true, true, true])
    }

    /// `sha256` is chosen whenever it is offered, `none` only when it is the only known algorithm offered, and a server
    /// offering neither cannot be used.
    @Test func lookupPrefersSha256AndAllowsNoneOnlyAlone() {
        // Arrange
        let offers = [["none", "sha256"], ["sha256"], ["none"], ["org.example.x", "none"], ["org.example.x"], []]

        // Act
        let choices = offers.map(IdentityLookupAlgorithm.choice(offered:))

        // Assert
        #expect(choices == [.hashed, .hashed, .unhashedOnly, .unhashedOnly, .unsupported, .unsupported])
    }

    /// A policy is shown in the first of the user's languages it offers, else English, else its first language; a policy
    /// counts as accepted when the URL of any of its languages is in `m.accepted_terms`.
    @Test func termsChooseTheUsersLanguageAndCountAnyLanguageAsAccepted() throws {
        // Arrange
        let text = """
            {"policies":{"privacy":{"version":"1","en":{"name":"Privacy","url":"https://id/privacy-en"},"de":{"name":"Datenschutz","url":"https://id/privacy-de"}},\
            "terms":{"version":"2","en":{"name":"Terms","url":"https://id/terms-en"},"fr":{"name":"Conditions","url":"https://id/terms-fr"}},\
            "rules":{"version":"3","ja":{"name":"規約","url":"https://id/rules-ja"},"it":{"name":"Regole","url":"https://id/rules-it"}}}}
            """
        let response = try IdentityGetTermsResponse(json: try JSONDocument.parse(Array(text.utf8)).root)

        // Act
        let terms = IdentityTerms(response, languages: ["fr"])
        let missing = terms.missing(accepted: ["https://id/privacy-de", "https://other/terms"])

        // Assert
        #expect(terms.policies.map(\.url) == ["https://id/privacy-en", "https://id/rules-it", "https://id/terms-fr"])
        #expect(terms.policies.map(\.language) == ["en", "it", "fr"])
        #expect(missing.map(\.id) == ["rules", "terms"])
    }
}

internal import FabricCore
internal import FabricJSON

/// The terms step of identity-service-api.md "Terms of service" as pure functions (EI 1.37): which of an identity
/// server's policies the user still has to accept, each in the language Fabric shows it in.
///
/// "When clients receive the error, they are expected to make a call to `GET /terms` to find out what terms the server
/// offers. The client compares this to the `m.accepted_terms` account data for the user ... and presents the user with
/// option to accept the still-missing terms of service." A policy counts as accepted when the URL of any of its
/// languages is in `m.accepted_terms` ("Servers SHOULD consider acceptance of any one language's URL as acceptance for
/// all other languages of that policy").
///
/// ```swift
/// let terms = IdentityTerms(response, languages: ["fr", "en"])
/// let missing = terms.missing(accepted: acceptedURLs)
/// ```
package struct IdentityTerms: Sendable, Equatable {
    /// Every policy the server offers, in the chosen language, ordered by policy ID.
    package let policies: [IdentityTermsPolicy]
    /// Every URL of every language of each policy, by policy ID.
    private let urls: [String: Set<String>]

    /// The policies of `response`, each in the first of `languages` it offers, else English, else its first language in
    /// code order; a language entry without a usable `name` and `url` is skipped, and a policy with none is left out.
    package init(_ response: IdentityGetTermsResponse, languages: [String]) {
        var chosen: [IdentityTermsPolicy] = []
        var urls: [String: Set<String>] = [:]
        for (key, policy) in response.policies.entries.sorted(by: { $0.key < $1.key }) {
            let translations = Self.translations(of: policy)
            urls[key.rawValue] = Set(translations.values.map(\.url))
            let preference = languages + ["en"] + translations.keys.sorted()
            guard let language = preference.first(where: { translations[$0] != nil }), let translation = translations[language] else {
                continue
            }
            chosen.append(
                IdentityTermsPolicy(id: key.rawValue, version: policy.version, name: UserText(translation.name), url: translation.url, language: language))
        }
        policies = chosen
        self.urls = urls
    }

    /// The policies none of whose URLs `accepted` lists.
    package func missing(accepted: [String]) -> [IdentityTermsPolicy] {
        let known = Set(accepted)
        return policies.filter { policy in (urls[policy.id] ?? []).isDisjoint(with: known) }
    }

    /// The language entries of one policy object: its members other than `version` that are objects with string
    /// `name` and `url`.
    private static func translations(of policy: IdentityGetTermsResponsePoliciesValue) -> [String: Translation] {
        var found: [String: Translation] = [:]
        for member in policy.extensions.members {
            guard case .object(let entry) = member.value, case .string(let name)? = entry["name"], case .string(let url)? = entry["url"] else {
                continue
            }
            found[member.key.rawValue] = Translation(name: name, url: url)
        }
        return found
    }

    /// One language of a policy.
    private struct Translation: Sendable, Equatable {
        /// The translated name.
        let name: String
        /// The URL in that language.
        let url: String
    }
}

internal import FabricCore
internal import Foundation

/// A third-party identifier in its canonical form (appendices "3PID Types"): the form a lookup hashes, a bind names and
/// an invitation addresses.
package struct ThreePidAddress: Sendable, Hashable {
    /// The namespace.
    package let medium: ThreePidMedium
    /// The canonical address: an email address case-folded, a phone number as an MSISDN (digits only).
    package let address: String

    /// An email address as typed: whitespace around it dropped, then case-folded without a locale ("implementations
    /// are expected to apply the unicode case-folding algorithm", so `Strauß@Example.com` is `strauss@example.com`). It
    /// must be `user@domain` with neither part empty and no space, angle bracket or `mailto:` prefix.
    package init(email text: String) throws(ThreePidAddressError) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, !trimmed.lowercased().hasPrefix("mailto:"),
            !trimmed.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" })
        else {
            throw .notAnEmailAddress
        }
        medium = .email
        address = trimmed.folding(options: [.caseInsensitive], locale: nil)
    }

    /// A phone number as typed in international form: spaces, dots, dashes, brackets and a leading `+` dropped, the
    /// rest 2 to 15 ASCII digits (E.164; "MSISDNs do not include a leading '+'").
    package init(phone text: String) throws(ThreePidAddressError) {
        let separators: Set<Character> = [" ", ".", "-", "(", ")"]
        var kept = text.trimmingCharacters(in: .whitespacesAndNewlines).filter { !separators.contains($0) }
        if kept.hasPrefix("+") {
            kept.removeFirst()
        }
        guard (2...15).contains(kept.count), kept.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw .notAPhoneNumber
        }
        medium = .msisdn
        address = kept
    }
}

/// The namespaces of third-party identifiers Fabric looks up, binds and invites.
package enum ThreePidMedium: String, Sendable, Hashable, CaseIterable {
    /// Email addresses.
    case email
    /// Phone numbers (MSISDN).
    case msisdn
}

/// Why typed text is not an address.
package enum ThreePidAddressError: Error, Sendable, Hashable {
    /// Not an email address in `user@domain` form.
    case notAnEmailAddress
    /// Not a phone number of 2 to 15 digits.
    case notAPhoneNumber
}

/// The algorithm a lookup uses, as `/hash_details` offers them (identity-service-api.md "Association lookup").
package enum IdentityLookupAlgorithm: String, Sendable, Hashable {
    /// `sha256`: required of every server and preferred.
    case sha256
    /// `none`: the addresses in clear text, only when it is all the server offers and the user agreed (owner decision
    /// 8, the shared "Send Addresses Without Hashing?" sheet).
    case none

    /// The algorithm to use with a server that offers `offered`: `sha256` whenever it is offered, `none` when it is
    /// the only known one offered, nothing otherwise.
    package static func choice(offered: [String]) -> IdentityLookupChoice {
        if offered.contains(sha256.rawValue) {
            return .hashed
        }
        return offered.contains(none.rawValue) ? .unhashedOnly : .unsupported
    }
}

/// Which lookup a server's `/hash_details` allows.
package enum IdentityLookupChoice: Sendable, Hashable {
    /// SHA-256 hashed lookups.
    case hashed
    /// Only clear-text lookups, which need the user's consent for this server first.
    case unhashedOnly
    /// No algorithm Fabric supports.
    case unsupported
}

/// The query strings of the lookup algorithms (identity-service-api.md "sha256" and "none").
package enum IdentityLookupHashing {
    /// `<address> <medium> <pepper>` through SHA-256 (RFC 4634), as URL-safe unpadded Base64.
    package static func sha256(_ address: ThreePidAddress, pepper: String) -> String {
        Base64URLText.encode(Sha256.hash(Array("\(address.address) \(address.medium.rawValue) \(pepper)".utf8)))
    }

    /// `<address> <medium>`, the clear-text query of `none`.
    package static func plain(_ address: ThreePidAddress) -> String {
        "\(address.address) \(address.medium.rawValue)"
    }

    /// The query of `address` under `algorithm` with `pepper`.
    package static func query(_ address: ThreePidAddress, algorithm: IdentityLookupAlgorithm, pepper: String) -> String {
        switch algorithm {
        case .sha256: sha256(address, pepper: pepper)
        case .none: plain(address)
        }
    }
}

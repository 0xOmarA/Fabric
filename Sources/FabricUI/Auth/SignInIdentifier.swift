package import FabricAPI
internal import FabricJSON
package import Foundation

/// What the password sign-in's one name field means (ES 1.4.3, DESIGN 3.22.5 "Account field"; `login.yaml`,
/// `user_identifier.yaml`): a Matrix ID or its local part, an email address or a phone number bound to the account. The
/// spec lets a client name the account by such an identifier "rather than giving the `user` explicitly", so the field
/// takes all three and this decides which identifier `POST /login` carries:
///
/// - text starting with `@` is `m.id.user` (a Matrix ID, sent as typed);
/// - text with an `@` that is not its first character is an email address: a user ID's local part cannot contain `@`,
///   so it can be nothing else. It becomes `m.id.thirdparty` with medium `email` and the address trimmed and
///   case-folded (the 3PID appendix's canonical form: `Strauß@Example.com` is `strauss@example.com`);
/// - text that reads as a number (`readsAsNumber(_:)`: digits with the separators people type, with or without a
///   leading `+`) is `m.id.phone` with `phone` as typed (trimmed) and `country` from the region pop-up, which starts at
///   the Mac's region. The spec defines `country` as the country the number "should be parsed as if it were dialled
///   from" and leaves canonicalising to the server, so `+44 7700 900123` with the United States selected sends
///   `{country: "US", phone: "+44 7700 900123"}`; Fabric never derives a country from a calling code and never sends
///   medium `msisdn` at sign-in;
/// - anything else is `m.id.user`.
///
/// A user name made only of digits (`12345`, a valid local part) therefore reads as a number; its owner types the full
/// Matrix ID (`@12345:example.org`), and a refused digits-only entry carries `UserNameHint` so the page says so. No
/// server fact gates the third-party forms: they are part of `m.login.password` itself, which the sheet offers only when
/// the server lists it, and a server that keeps no such address refuses it like a wrong password.
///
/// ```swift
/// SignInIdentifier.identifier(for: " Ada@Example.org ", region: us)  // .thirdParty(medium: "email", address: "ada@example.org", ...)
/// SignInIdentifier.identifier(for: "+44 7700 900123", region: us)    // .phone(country: "US", phone: "+44 7700 900123", ...)
/// SignInIdentifier.identifier(for: "@ada:example.org", region: us)   // .user("@ada:example.org")
/// ```
nonisolated package enum SignInIdentifier {
    /// The characters a number may be typed with besides its digits.
    private static let separators: Set<Character> = [" ", "-", ".", "(", ")"]

    /// What `text` stands for: a user ID, an email address, or a number read as dialled from `region`.
    package static func identifier(for text: String, region: PhoneRegion) -> UserIdentifier {
        switch reading(of: text) {
        case .user: .user(text)
        case .email(let address): .thirdParty(medium: "email", address: address, extensions: JSONObject())
        case .number(let number): .phone(country: region.code, phone: number, extensions: JSONObject())
        }
    }

    /// Whether `text` reads as a phone number, so the page shows the region pop-up under the field (DESIGN 3.22.5): after
    /// trimming, an optional leading `+`, then only digits, spaces, hyphens, dots and parentheses, with at least one
    /// digit.
    package static func readsAsNumber(_ text: String) -> Bool {
        if case .number = reading(of: text) {
            return true
        }
        return false
    }

    /// What `text` reads as.
    static func reading(of text: String) -> FieldReading {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") {
            return .user
        }
        if trimmed.contains("@") {
            return .email(trimmed.folding(options: .caseInsensitive, locale: nil))
        }
        let body = trimmed.hasPrefix("+") ? trimmed.dropFirst() : Substring(trimmed)
        let digits = body.filter { $0.isASCII && $0.isWholeNumber }.count
        let onlyNumberCharacters = body.allSatisfy { ($0.isASCII && $0.isWholeNumber) || separators.contains($0) }
        return digits > 0 && onlyNumberCharacters ? .number(trimmed) : .user
    }

    /// The local part a refused entry may have meant (DESIGN 3.22.5): an entry of digits alone, with no `+`, reads as a
    /// number, yet `12345` is also a valid user name, so the refusal tells its owner to type the full Matrix ID.
    static func digitsOnlyEntry(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isWholeNumber }) else {
            return nil
        }
        return trimmed
    }
}

/// What the name field's text reads as.
nonisolated enum FieldReading: Equatable {
    /// A Matrix ID or user name.
    case user
    /// An email address, canonical (trimmed and case-folded).
    case email(String)
    /// A phone number, trimmed and otherwise as typed.
    case number(String)
}

/// The country a number typed into the sign-in field is dialled from: the region pop-up's selection, which starts at the
/// Mac's region (DESIGN 3.22.5). An ISO 3166-1 alpha-2 code, the `country` of `m.id.phone`.
nonisolated package struct PhoneRegion: Sendable, Hashable {
    /// The two upper-case letters.
    package let code: String

    /// The region of `code`, upper-cased; `nil` unless it is two ASCII letters.
    package init?(code: String) {
        let upper = code.uppercased()
        guard upper.utf8.count == 2, upper.utf8.allSatisfy({ (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) }) else {
            return nil
        }
        self.code = upper
    }

    /// The region `locale` names, when it names a country (`Locale.Region` codes such as `001` for the world are not
    /// countries); the production composition passes the Mac's current locale.
    package init?(_ locale: Locale) {
        guard let identifier = locale.region?.identifier else {
            return nil
        }
        self.init(code: identifier)
    }
}

/// The user-name hint of a refused digits-only entry (DESIGN 3.22.5): "If 12345 is your user name, enter
/// @12345:example.org instead."
nonisolated package struct UserNameHint: Sendable, Equatable {
    /// The entry as typed (trimmed), such as `12345`.
    package let entry: String
    /// The Matrix ID to type instead, such as `@12345:example.org`.
    package let matrixID: String

    /// The hint for `entry` on the server named `serverName`.
    package init(entry: String, serverName: String) {
        self.entry = entry
        matrixID = "@\(entry):\(serverName)"
    }
}

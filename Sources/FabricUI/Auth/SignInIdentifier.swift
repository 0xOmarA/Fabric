package import FabricAPI
internal import FabricJSON
internal import Foundation

/// What the password sign-in's one name field means (ES 1.4.3, `_index.md` "Password-based"): a Matrix ID or its local
/// part, an email address or a phone number bound to the account through `/account/3pid`. The spec lets a client name
/// the account by such a third-party identifier "rather than giving the `user` explicitly", so the field takes all
/// three and this decides which identifier `POST /login` carries:
///
/// - text starting with `@`, or without any `@`, is `m.id.user` (a Matrix ID or local part, sent as typed);
/// - text with an `@` that is not its first character is an email address: a user ID's local part cannot contain
///   `@`, so it can be nothing else. It becomes `m.id.thirdparty` with medium `email` and the address trimmed and
///   case-folded (the 3PID appendix's canonical form: `Strauß@Example.com` is `strauss@example.com`);
/// - text starting with `+` followed only by digits, spaces, dashes and parentheses, with 8 to 15 digits (E.164), is
///   a phone number: `m.id.thirdparty` with medium `msisdn` and the digits alone (MSISDNs carry no `+`);
/// - anything else is `m.id.user`.
///
/// The phone form cannot hide a real user name: a local part that is `+` and digits only is not a name anyone signs in
/// with, and if the server knows no such 3PID it answers 403, which the sheet shows as wrong credentials, the same as a
/// mistyped name. No server fact gates the third-party forms: they are part of `m.login.password` itself, which the
/// sheet offers only when the server lists it, and a server that keeps no 3PIDs refuses them as unknown.
///
/// ```swift
/// SignInIdentifier.identifier(for: " Ada@Example.org ")   // .thirdParty(medium: "email", address: "ada@example.org", ...)
/// SignInIdentifier.identifier(for: "+44 7700 900000")     // .thirdParty(medium: "msisdn", address: "447700900000", ...)
/// SignInIdentifier.identifier(for: "@ada:example.org")    // .user("@ada:example.org")
/// ```
nonisolated package enum SignInIdentifier {
    /// The fewest digits a phone number of the field may have.
    private static let minimumPhoneDigits = 8
    /// The most digits an E.164 number has.
    private static let maximumPhoneDigits = 15

    /// The identifier `text` stands for.
    package static func identifier(for text: String) -> UserIdentifier {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") || !trimmed.contains("@") {
            if let msisdn = phoneNumber(trimmed) {
                return .thirdParty(medium: "msisdn", address: msisdn, extensions: JSONObject())
            }
            return .user(text)
        }
        return .thirdParty(medium: "email", address: trimmed.folding(options: .caseInsensitive, locale: nil), extensions: JSONObject())
    }

    /// The MSISDN of `text` when it is a phone number in international form: `+`, then only digits and the
    /// separators people type (spaces, dashes, parentheses), with an E.164 number of digits.
    private static func phoneNumber(_ text: String) -> String? {
        guard text.hasPrefix("+") else {
            return nil
        }
        var digits = ""
        for character in text.dropFirst() {
            if character.isASCII, character.isWholeNumber {
                digits.append(character)
            } else if !" -()".contains(character) {
                return nil
            }
        }
        return (minimumPhoneDigits...maximumPhoneDigits).contains(digits.count) ? digits : nil
    }
}

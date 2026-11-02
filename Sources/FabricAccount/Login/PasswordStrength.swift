package import FabricCore

/// One of the complexity requirements the specification asks a client to enforce for a new password
/// (`_index.md`, "Password management": "a lower-case letter, an upper-case letter, a number and a symbol and be at a
/// minimum 8 characters in length"). The cases are in the order the forms name them.
package enum PasswordRequirement: Sendable, Hashable, CaseIterable {
    /// At least `PasswordStrength.minimumLength` characters, counted as the user sees them (grapheme clusters), so a
    /// password of accented or emoji characters is not judged by its UTF-8 bytes.
    case minimumLength
    /// A lowercase letter of any script (`Character.isLowercase`).
    case lowercaseLetter
    /// An uppercase letter of any script (`Character.isUppercase`).
    case uppercaseLetter
    /// A number of any script (`Character.isNumber`).
    case digit
    /// A character that is neither a letter nor a number: punctuation, a symbol or a space.
    case symbol
}

/// The requirements a weak password misses: never empty, in `PasswordRequirement.allCases` order whatever order they
/// were given in, so two shortfalls of the same requirements are equal.
package struct PasswordShortfall: Error, Sendable, Hashable {
    /// The unmet requirements, at least one.
    package let unmet: [PasswordRequirement]

    /// The shortfall of `unmet`, or nil when nothing is unmet: a password that meets every requirement has no
    /// shortfall, so an empty one cannot exist.
    package init?(_ unmet: some Sequence<PasswordRequirement>) {
        let missing = Set(unmet)
        guard !missing.isEmpty else {
            return nil
        }
        self.unmet = PasswordRequirement.allCases.filter(missing.contains)
    }
}

/// The one password-strength rule of Fabric (EI 1.9, ES 1.4.3): every form that sets a new password (registration,
/// the password change, the guest upgrade's password) judges the typed text with it before anything is sent, so a
/// weak password never costs a request, a UIA stage or a server's `M_WEAK_PASSWORD`. The rule is the specification's
/// and the same on every server: a server with a stricter policy still answers `M_WEAK_PASSWORD`, which each form
/// shows as its own notice.
///
/// ```swift
/// switch PasswordStrength(assessing: typed) {
/// case .strong: submit()
/// case .weak(let shortfall): show(shortfall.unmet)
/// }
/// ```
package enum PasswordStrength: Sendable, Hashable {
    /// Every requirement holds.
    case strong
    /// These requirements are missing.
    case weak(PasswordShortfall)

    /// The specification's minimum length in characters.
    package static let minimumLength = 8

    /// The verdict on `candidate`, the text as the user typed it.
    package init(assessing candidate: String) {
        var met = Set<PasswordRequirement>()
        if candidate.count >= Self.minimumLength {
            met.insert(.minimumLength)
        }
        for character in candidate {
            if character.isLowercase {
                met.insert(.lowercaseLetter)
            } else if character.isUppercase {
                met.insert(.uppercaseLetter)
            } else if character.isNumber {
                met.insert(.digit)
            } else if !character.isLetter {
                met.insert(.symbol)
            }
        }
        if let shortfall = PasswordShortfall(PasswordRequirement.allCases.filter { !met.contains($0) }) {
            self = .weak(shortfall)
        } else {
            self = .strong
        }
    }
}

/// A new password that passed `PasswordStrength`: the only way to build the registration's password or a password
/// change, so no code path can send a weak one. It wraps the `Passphrase` the request encoders reveal and, like it,
/// reflects as its type name only.
///
/// ```swift
/// let password = try StrongPassword(typed)   // throws the shortfall of a weak one
/// let change = ChangePasswordOperation(newPassword: password, otherSessions: .keep)
/// ```
package struct StrongPassword: Sendable, Equatable, CustomReflectable {
    /// The password for the request body.
    package let passphrase: Passphrase

    /// The strong password `text`, or the shortfall of a weak one.
    package init(_ text: String) throws(PasswordShortfall) {
        switch PasswordStrength(assessing: text) {
        case .strong: passphrase = Passphrase(text)
        case .weak(let shortfall): throw shortfall
        }
    }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

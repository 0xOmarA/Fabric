/// The scan every exported log line passes before it is written (backbone 7.6, PN 1.14): recovery-key-shaped and
/// token-shaped strings are replaced, so a secret that reached a log line by a path the unloggable types do not
/// cover never leaves the Mac in an export.
///
/// | Shape | Matches | Replacement |
/// |---|---|---|
/// | recovery key | 48 base58 characters starting `Es`, written together or in groups of four separated by single spaces (the spec's key representation, EI 1.25) | `<redacted recovery key>` |
/// | prefixed token | `syt_`, `syr_`, `mat_`, `mar_`, `mct_` or `mcr_` followed by token characters | `<redacted token>` |
/// | bare token | a run of 32 or more token characters (letters, digits, `-`, `_`, `.`, `~`, `+`, `/`, `=`) holding an upper-case letter, a lower-case letter and a digit | `<redacted token>` |
/// | byte array | 16 or more decimal numbers of at most three digits separated by commas: how `String(describing:)` prints a `[UInt8]` field (a store ID, a key check, a digest) of a value logged as public | `<redacted bytes>` |
///
/// Fabric's own identifiers in logs (lower-case hex keys and build IDs, nids, hash-masked values of 24 characters)
/// have none of these shapes and survive the scan; a homeserver's random access token (tuwunel: 32 mixed-case
/// alphanumerics) does not.
///
/// ```swift
/// let line = LogExportSecretScanner.redact(entry.composedMessage)
/// ```
package enum LogExportSecretScanner {
    /// What replaces a recovery key.
    package static let recoveryKeyReplacement = "<redacted recovery key>"
    /// What replaces a token.
    package static let tokenReplacement = "<redacted token>"
    /// What replaces a printed byte array.
    package static let bytesReplacement = "<redacted bytes>"

    /// `text` with every secret-shaped string replaced.
    package static func redact(_ text: String) -> String {
        let withoutKeys = text.replacing(recoveryKey) { _ in recoveryKeyReplacement }
        let withoutPrefixed = withoutKeys.replacing(prefixedToken) { _ in tokenReplacement }
        let withoutTokens = withoutPrefixed.replacing(bareToken) { match in
            isMixed(match.output) ? tokenReplacement : String(match.output)
        }
        return withoutTokens.replacing(byteArray) { _ in bytesReplacement }
    }

    /// A printed byte array: 16 or more numbers of one to three digits, each after the first preceded by a comma and
    /// optional spaces (`[12, 0, 255, …]` as reflection prints a `[UInt8]`).
    static var byteArray: Regex<Substring> {
        #/\b[0-9]{1,3}(?:, *[0-9]{1,3}){15,}\b/#
    }

    /// The spec's recovery key representation: `Es` and 46 more base58 characters, optionally grouped by fours.
    static var recoveryKey: Regex<Substring> {
        #/Es[1-9A-HJ-NP-Za-km-z]{2}(?: ?[1-9A-HJ-NP-Za-km-z]{4}){11}/#
    }

    /// The access and refresh token prefixes of Synapse and the Matrix Authentication Service.
    static var prefixedToken: Regex<Substring> {
        #/\b(?:syt|syr|mat|mar|mct|mcr)_[A-Za-z0-9_\-.~+\/=]+/#
    }

    /// A long run of token characters; `redact` replaces it only when it mixes cases and digits.
    static var bareToken: Regex<Substring> {
        #/[A-Za-z0-9_\-.~+\/=]{32,}/#
    }

    /// Whether a run holds an upper-case letter, a lower-case letter and a digit.
    private static func isMixed(_ run: Substring) -> Bool {
        let scalars = run.unicodeScalars
        return scalars.contains { ("A"..."Z").contains($0) } && scalars.contains { ("a"..."z").contains($0) }
            && scalars.contains { ("0"..."9").contains($0) }
    }
}

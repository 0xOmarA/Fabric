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

    /// `text` with every secret-shaped string replaced. Each shape's pattern runs only on a text that `SecretShapes`
    /// found could hold it: a pattern costs about 50 µs a line however short, and an export of a million lines spent
    /// over three minutes in them (measured 2026-11-15: 193 µs a line for the four), while almost no line holds any.
    package static func redact(_ text: String) -> String {
        let shapes = SecretShapes(text)
        guard shapes.any else {
            return text
        }
        var redacted = text
        if shapes.recoveryKey {
            redacted = redacted.replacing(recoveryKey) { _ in recoveryKeyReplacement }
        }
        if shapes.prefixedToken {
            redacted = redacted.replacing(prefixedToken) { _ in tokenReplacement }
        }
        if shapes.bareToken {
            redacted = redacted.replacing(bareToken) { match in
                isMixed(match.output) ? tokenReplacement : String(match.output)
            }
        }
        if shapes.byteArray {
            redacted = redacted.replacing(byteArray) { _ in bytesReplacement }
        }
        return redacted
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

    /// Which shapes a text could hold, from one pass over its bytes: each is a condition every match of its pattern
    /// meets, so a shape found false is one its pattern would not have matched. The patterns match only ASCII
    /// characters, each one byte in UTF-8, so a run of matching characters is a run of matching bytes as long. A
    /// replacement made earlier in `redact` never makes a later pattern match: it starts and ends with `<` and `>`,
    /// which no shape holds, and adds no comma.
    struct SecretShapes {
        /// `Es` occurs: a recovery key starts with it.
        let recoveryKey: Bool
        /// `syt_`, `syr_`, `mat_`, `mar_`, `mct_` or `mcr_` occurs.
        let prefixedToken: Bool
        /// A run of 32 or more token characters occurs.
        let bareToken: Bool
        /// 15 or more commas occur: a byte array has 16 numbers between them.
        let byteArray: Bool

        /// The shapes `text` could hold.
        init(_ text: String) {
            var recoveryKey = false
            var prefixedToken = false
            var longestRun = 0
            var run = 0
            var commas = 0
            var last: (UInt8, UInt8, UInt8) = (0, 0, 0)
            for byte in text.utf8 {
                if byte == UInt8(ascii: "s"), last.2 == UInt8(ascii: "E") {
                    recoveryKey = true
                }
                if byte == UInt8(ascii: "_"), Self.prefixes.contains(where: { $0 == last }) {
                    prefixedToken = true
                }
                if byte == UInt8(ascii: ",") {
                    commas &+= 1
                }
                if Self.isTokenByte(byte) {
                    run &+= 1
                    longestRun = max(longestRun, run)
                } else {
                    run = 0
                }
                last = (last.1, last.2, byte)
            }
            self.recoveryKey = recoveryKey
            self.prefixedToken = prefixedToken
            bareToken = longestRun >= 32
            byteArray = commas >= 15
        }

        /// Whether any shape could be held.
        var any: Bool {
            recoveryKey || prefixedToken || bareToken || byteArray
        }

        /// The token prefixes, as their three bytes.
        private static let prefixes: [(UInt8, UInt8, UInt8)] = ["syt", "syr", "mat", "mar", "mct", "mcr"].map(threeBytes)

        /// The three bytes of a three-letter ASCII word.
        private static func threeBytes(_ word: String) -> (UInt8, UInt8, UInt8) {
            let bytes = Array(word.utf8)
            return (bytes[0], bytes[1], bytes[2])
        }

        /// Whether `byte` is a token character: a letter, a digit, `-`, `_`, `.`, `~`, `+`, `/` or `=`.
        private static func isTokenByte(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"): true
            case UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "~"), UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="): true
            default: false
            }
        }
    }

    /// Whether a run holds an upper-case letter, a lower-case letter and a digit.
    private static func isMixed(_ run: Substring) -> Bool {
        let scalars = run.unicodeScalars
        return scalars.contains { ("A"..."Z").contains($0) } && scalars.contains { ("a"..."z").contains($0) }
            && scalars.contains { ("0"..."9").contains($0) }
    }
}

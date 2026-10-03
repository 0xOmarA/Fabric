/// Why an identifier failed its grammar (backbone 8.5; spec appendices, "Identifier Grammar").
package enum IdentifierError: Error, Sendable, Equatable {
    /// The text is empty or holds only the sigil.
    case empty
    /// The text exceeds the identifier's byte limit.
    case tooLong(bytes: Int, limit: Int)
    /// The text does not start with the identifier's sigil.
    case missingSigil(expected: Character)
    /// A `localpart:domain` identifier has no `:`.
    case missingServerName
    /// The server name breaks the server-name grammar.
    case invalidServerName
    /// The localpart contains a character the grammar does not allow.
    case invalidLocalpart
    /// The text contains U+0000.
    case containsNul
    /// The text breaks the identifier's own format (hex digits, URI shape, character set).
    case invalidFormat

    /// The stable name used in decoding constraint violations.
    var ruleName: String {
        switch self {
        case .empty: "empty"
        case .tooLong: "tooLong"
        case .missingSigil: "missingSigil"
        case .missingServerName: "missingServerName"
        case .invalidServerName: "invalidServerName"
        case .invalidLocalpart: "invalidLocalpart"
        case .containsNul: "containsNul"
        case .invalidFormat: "invalidFormat"
        }
    }
}

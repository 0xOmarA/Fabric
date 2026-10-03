/// Why a JSON text failed the grammar (backbone 8.1).
///
/// Only broken grammar is an error: a bad token, truncation, unbalanced brackets, a control character
/// outside a string, `NaN` or `Infinity`. Content defects inside strings and objects (invalid UTF-8, lone
/// surrogate escapes, duplicate keys) never fail a parse; they mark the value instead (`JSONStringForm`,
/// `JSONKeyUniqueness`), so one poisoned item never makes a whole response unparseable (C47, C97).
package enum JSONParseError: Error, Sendable, Equatable {
    /// The text ended inside a value, or no value was found at all.
    case unexpectedEnd(offset: Int)
    /// A byte that the grammar does not allow at this position.
    case unexpectedByte(UInt8, offset: Int)
    /// A backslash escape that is not one of `\" \\ \/ \b \f \n \r \t \uXXXX`.
    case invalidEscape(offset: Int)
    /// Bytes other than whitespace follow the complete top-level value.
    case trailingContent(offset: Int)
    /// The text is larger than the 4 GiB a tape can address.
    case documentTooLarge(byteCount: Int)
    /// Reading a file-backed body failed at this offset.
    case unreadable(offset: Int)
}

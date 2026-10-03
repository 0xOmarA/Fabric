/// One token of a JSON text.
enum JSONToken {
    /// `{` at this offset.
    case objectStart(offset: Int)
    /// `}`; `end` is the offset just past it.
    case objectEnd(end: Int)
    /// `[` at this offset.
    case arrayStart(offset: Int)
    /// `]`; `end` is the offset just past it.
    case arrayEnd(end: Int)
    /// An object key.
    case key(JSONStringToken)
    /// A string value.
    case string(JSONStringToken)
    /// A number value.
    case number(JSONByteRange)
    /// `true`, `false` or `null`.
    case literal(JSONLiteral, JSONByteRange)
    /// The complete document has been read.
    case end
}

/// A string or key token.
struct JSONStringToken {
    /// The bytes from the opening quote to just past the closing quote.
    let range: JSONByteRange
    /// Whether the raw bytes are the value, need unescaping, or needed repair.
    let form: JSONStringForm
    /// The raw bytes between the quotes, when the caller asked for them.
    let captured: [UInt8]
}

/// The three literal tokens.
enum JSONLiteral {
    /// `true`.
    case `true`
    /// `false`.
    case `false`
    /// `null`.
    case null
}

/// A half-open byte range of a token or value.
struct JSONByteRange {
    /// The first byte.
    let start: Int
    /// Just past the last byte.
    let end: Int
}

/// Whether the tokenizer keeps the raw bytes of a key token.
enum KeyCapture {
    /// The caller can read the bytes elsewhere (in-memory tape) or does not need them.
    case skip
    /// The caller needs the key's bytes because the input is streamed from a file.
    case keep
}

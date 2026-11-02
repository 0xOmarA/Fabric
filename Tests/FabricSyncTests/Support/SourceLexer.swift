/// A token of Swift source as the scan needs it.
enum SourceToken: Equatable {
    /// An identifier or keyword.
    case word(String)
    /// A string literal's value.
    case string(String)
    /// Any other character outside comments and literals, as its scalar (the scan compares only ASCII ones).
    case punct(Unicode.Scalar)
}

/// A lexer that skips comments and decodes string literals (single-line, multi-line and raw).
///
/// It reads the file's UTF-8 bytes: every delimiter it looks for is ASCII, so comparisons are byte comparisons, and
/// only a byte of a multi-byte character outside a literal or comment is decoded to a scalar, to decide whether it
/// continues an identifier.
enum SourceLexer {
    /// The tokens of the UTF-8 text `bytes`.
    static func tokens(of bytes: [UInt8]) -> [SourceToken] {
        var cursor = LexCursor(bytes: bytes)
        var tokens: [SourceToken] = []
        while let token = cursor.next() {
            tokens.append(token)
        }
        return tokens
    }
}

/// The position of the lexer in one file.
private struct LexCursor {
    /// The file's UTF-8 bytes.
    let bytes: [UInt8]
    /// The current position.
    var position = 0

    /// `/`.
    private static let slash = UInt8(ascii: "/")
    /// `*`.
    private static let star = UInt8(ascii: "*")
    /// `"`.
    private static let quote = UInt8(ascii: "\"")
    /// `#`.
    private static let hash = UInt8(ascii: "#")
    /// `\`.
    private static let backslash = UInt8(ascii: "\\")
    /// A line feed.
    private static let newline = UInt8(ascii: "\n")
    /// `"""`.
    private static let tripleQuote: [UInt8] = Array("\"\"\"".utf8)
    /// `"#`.
    private static let rawEnd: [UInt8] = Array("\"#".utf8)
    /// `"`.
    private static let singleQuote: [UInt8] = [quote]

    /// The next token, skipping whitespace and comments; `nil` at the end.
    mutating func next() -> SourceToken? {
        while position < bytes.count {
            let byte = bytes[position]
            if byte < 0x80 {
                if let token = nextASCII(byte) {
                    return token
                }
            } else {
                let scalar = scalar(at: position)
                if scalar.value.properties.isWhitespace {
                    position += scalar.length
                } else if Self.isWordScalar(scalar.value) {
                    return .word(readWord())
                } else {
                    position += scalar.length
                    return .punct(scalar.value)
                }
            }
        }
        return nil
    }

    /// The token that starts with the ASCII byte `first` at the position, or `nil` after skipping whitespace or a comment.
    private mutating func nextASCII(_ first: UInt8) -> SourceToken? {
        if Self.isASCIIWhitespace(first) {
            position += 1
            return nil
        }
        if first == Self.slash, byte(at: position + 1) == Self.slash {
            skipLine()
            return nil
        }
        if first == Self.slash, byte(at: position + 1) == Self.star {
            skipBlockComment()
            return nil
        }
        if first == Self.hash, byte(at: position + 1) == Self.quote {
            position += 2
            return .string(readRaw())
        }
        if first == Self.quote {
            let terminator = starts(with: Self.tripleQuote) ? Self.tripleQuote : Self.singleQuote
            position += terminator.count
            return .string(read(until: terminator))
        }
        if Self.isASCIIWordByte(first) {
            return .word(readWord())
        }
        position += 1
        return .punct(Unicode.Scalar(first))
    }

    /// The byte at `index`, or `nil` past the end.
    private func byte(at index: Int) -> UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    /// Whether the bytes at the position start with `prefix`.
    private func starts(with prefix: [UInt8]) -> Bool {
        guard position + prefix.count <= bytes.count else {
            return false
        }
        for (offset, expected) in prefix.enumerated() where bytes[position + offset] != expected {
            return false
        }
        return true
    }

    /// The scalar that starts at `index` with its length in bytes; a malformed sequence reads as one replacement
    /// character per byte.
    private func scalar(at index: Int) -> DecodedScalar {
        var iterator = bytes[index...].makeIterator()
        var decoder = Unicode.UTF8()
        switch decoder.decode(&iterator) {
        case .scalarValue(let scalar):
            return DecodedScalar(value: scalar, length: UTF8.width(scalar))
        case .emptyInput, .error:
            return DecodedScalar(value: Unicode.Scalar(0xFFFD) ?? "?", length: 1)
        }
    }

    /// Reads an identifier: ASCII letters, digits and `_`, and any alphabetic or numeric non-ASCII scalar.
    private mutating func readWord() -> String {
        let start = position
        while position < bytes.count {
            let byte = bytes[position]
            if byte < 0x80 {
                guard Self.isASCIIWordByte(byte) else {
                    break
                }
                position += 1
            } else {
                let scalar = scalar(at: position)
                guard Self.isWordScalar(scalar.value) else {
                    break
                }
                position += scalar.length
            }
        }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }

    /// Whether an ASCII byte is whitespace (space, tab, line feed, vertical tab, form feed, carriage return).
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
    }

    /// Whether an ASCII byte belongs to an identifier.
    private static func isASCIIWordByte(_ byte: UInt8) -> Bool {
        let lowered = byte | 0x20
        return (lowered >= 0x61 && lowered <= 0x7A) || (byte >= 0x30 && byte <= 0x39) || byte == 0x5F
    }

    /// Whether a non-ASCII scalar belongs to an identifier.
    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    /// Skips past the end of the line.
    private mutating func skipLine() {
        while position < bytes.count, bytes[position] != Self.newline {
            position += 1
        }
        position += 1
    }

    /// Skips a block comment, nested ones included.
    private mutating func skipBlockComment() {
        var depth = 0
        repeat {
            if bytes[position] == Self.slash, byte(at: position + 1) == Self.star {
                depth += 1
                position += 2
            } else if bytes[position] == Self.star, byte(at: position + 1) == Self.slash {
                depth -= 1
                position += 2
            } else {
                position += 1
            }
        } while depth > 0 && position < bytes.count
    }

    /// Reads a literal's value up to `terminator`, decoding escapes and line continuations.
    private mutating func read(until terminator: [UInt8]) -> String {
        var value: [UInt8] = []
        while position < bytes.count, !starts(with: terminator) {
            if bytes[position] == Self.backslash, position + 1 < bytes.count {
                let escaped = bytes[position + 1]
                position += 2
                switch escaped {
                case UInt8(ascii: "n"): value.append(Self.newline)
                case UInt8(ascii: "t"): value.append(UInt8(ascii: "\t"))
                case Self.newline: break
                default: value.append(escaped)
                }
            } else {
                value.append(bytes[position])
                position += 1
            }
        }
        position += terminator.count
        return String(decoding: value, as: UTF8.self)
    }

    /// Reads a single-hash raw string up to `"#`, without decoding escapes.
    private mutating func readRaw() -> String {
        let start = position
        while position < bytes.count, !starts(with: Self.rawEnd) {
            position += 1
        }
        let value = String(decoding: bytes[start..<min(position, bytes.count)], as: UTF8.self)
        position += 2
        return value
    }
}

/// One decoded scalar and the bytes it took.
private struct DecodedScalar {
    /// The scalar.
    let value: Unicode.Scalar
    /// Its length in UTF-8 bytes.
    let length: Int
}

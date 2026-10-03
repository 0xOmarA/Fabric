/// A token of Swift source as the scan needs it.
enum SourceToken: Equatable {
    /// An identifier or keyword.
    case word(String)
    /// A string literal's value.
    case string(String)
    /// Any other character outside comments and literals.
    case punct(Character)
}

/// A lexer that skips comments and decodes string literals (single-line, multi-line and raw).
enum SourceLexer {
    /// The tokens of `text`.
    static func tokens(of text: String) -> [SourceToken] {
        var cursor = LexCursor(scalars: Array(text.unicodeScalars))
        var tokens: [SourceToken] = []
        while let token = cursor.next() {
            tokens.append(token)
        }
        return tokens
    }
}

/// The position of the lexer in one file.
private struct LexCursor {
    /// The file's scalars.
    let scalars: [Unicode.Scalar]
    /// The current position.
    var position = 0

    /// The next token, skipping whitespace and comments; `nil` at the end.
    mutating func next() -> SourceToken? {
        while position < scalars.count {
            let scalar = scalars[position]
            if scalar.properties.isWhitespace {
                position += 1
            } else if starts(with: "//") {
                skip(to: "\n")
            } else if starts(with: "/*") {
                skipBlockComment()
            } else if starts(with: "#\"") {
                position += 2
                return .string(readRaw())
            } else if starts(with: "\"\"\"") {
                position += 3
                return .string(read(until: "\"\"\""))
            } else if scalar == "\"" {
                position += 1
                return .string(read(until: "\""))
            } else if isWordScalar(scalar) {
                let start = position
                while position < scalars.count, isWordScalar(scalars[position]) {
                    position += 1
                }
                return .word(String(String.UnicodeScalarView(scalars[start..<position])))
            } else {
                position += 1
                return .punct(Character(scalar))
            }
        }
        return nil
    }

    /// Whether the text at the position starts with `prefix`.
    private func starts(with prefix: String) -> Bool {
        scalars[position...].starts(with: prefix.unicodeScalars)
    }

    /// Whether a scalar belongs to an identifier.
    private func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_"
    }

    /// Skips past the next occurrence of `terminator`.
    private mutating func skip(to terminator: String) {
        while position < scalars.count, !starts(with: terminator) {
            position += 1
        }
        position += terminator.unicodeScalars.count
    }

    /// Skips a block comment, nested ones included.
    private mutating func skipBlockComment() {
        var depth = 0
        repeat {
            if starts(with: "/*") {
                depth += 1
                position += 2
            } else if starts(with: "*/") {
                depth -= 1
                position += 2
            } else {
                position += 1
            }
        } while depth > 0 && position < scalars.count
    }

    /// Reads a literal's value up to `terminator`, decoding escapes and line continuations.
    private mutating func read(until terminator: String) -> String {
        var value = String.UnicodeScalarView()
        while position < scalars.count, !starts(with: terminator) {
            if scalars[position] == "\\", position + 1 < scalars.count {
                let escaped = scalars[position + 1]
                position += 2
                switch escaped {
                case "n": value.append("\n")
                case "t": value.append("\t")
                case "\n": break
                default: value.append(escaped)
                }
            } else {
                value.append(scalars[position])
                position += 1
            }
        }
        position += terminator.unicodeScalars.count
        return String(value)
    }

    /// Reads a single-hash raw string up to `"#`, without decoding escapes.
    private mutating func readRaw() -> String {
        let start = position
        while position < scalars.count, !starts(with: "\"#") {
            position += 1
        }
        let value = String(String.UnicodeScalarView(scalars[start..<min(position, scalars.count)]))
        position += 2
        return value
    }
}

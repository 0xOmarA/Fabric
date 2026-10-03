/// A pull tokenizer that validates the JSON grammar of RFC 8259 one token at a time.
///
/// It is the single grammar implementation behind the tape parser (in-memory documents), the stream
/// reader's index pass over a spilled body and its part reader, so all three accept and refuse exactly
/// the same texts. Memory is bounded by the nesting stack and, when asked, the bytes of one key; the bytes
/// themselves come from a `ByteCursor`. Content defects (invalid UTF-8, lone surrogate escapes) never
/// fail; they are reported on the string token (`JSONStringForm.repaired`).
struct JSONTokenizer {
    /// Where the bytes come from.
    private var cursor: ByteCursor
    /// Open containers, innermost last.
    private var stack: [ContainerKind] = []
    /// What the grammar expects next.
    private var state: TokenizerState = .topValue

    /// Tokenizes the bytes a cursor yields.
    init(cursor: ByteCursor) {
        self.cursor = cursor
    }

    /// The number of open containers; 0 between top-level tokens.
    var depth: Int { stack.count }

    /// The next token. `capture` asks for the raw bytes of a key token; other tokens never capture.
    mutating func next(capture: KeyCapture = .skip) throws(JSONParseError) -> JSONToken {
        while true {
            try skipWhitespace()
            let offset = cursor.offset
            switch state {
            case .finished:
                return .end
            case .done:
                guard try cursor.peek() == nil else {
                    throw .trailingContent(offset: offset)
                }
                state = .finished
                return .end
            case .topValue, .objectValue, .arrayValue:
                return try value(at: offset)
            case .arrayValueOrEnd:
                if try require(at: offset) == UInt8(ascii: "]") {
                    return closeContainer(.array)
                }
                return try value(at: offset)
            case .objectKeyOrEnd:
                let byte = try require(at: offset)
                if byte == UInt8(ascii: "}") {
                    return closeContainer(.object)
                }
                return try key(byte, at: offset, capture: capture)
            case .objectKey:
                return try key(try require(at: offset), at: offset, capture: capture)
            case .objectColon:
                try expect(UInt8(ascii: ":"), at: offset)
                state = .objectValue
            case .objectCommaOrEnd:
                let byte = try require(at: offset)
                switch byte {
                case UInt8(ascii: ","):
                    cursor.advance()
                    state = .objectKey
                case UInt8(ascii: "}"):
                    return closeContainer(.object)
                default:
                    throw .unexpectedByte(byte, offset: offset)
                }
            case .arrayCommaOrEnd:
                let byte = try require(at: offset)
                switch byte {
                case UInt8(ascii: ","):
                    cursor.advance()
                    state = .arrayValue
                case UInt8(ascii: "]"):
                    return closeContainer(.array)
                default:
                    throw .unexpectedByte(byte, offset: offset)
                }
            }
        }
    }

    /// Reads one value token starting at `offset`.
    private mutating func value(at offset: Int) throws(JSONParseError) -> JSONToken {
        let byte = try require(at: offset)
        switch byte {
        case UInt8(ascii: "{"):
            cursor.advance()
            stack.append(.object)
            state = .objectKeyOrEnd
            return .objectStart(offset: offset)
        case UInt8(ascii: "["):
            cursor.advance()
            stack.append(.array)
            state = .arrayValueOrEnd
            return .arrayStart(offset: offset)
        case UInt8(ascii: "\""):
            let token = try string(at: offset, capture: .skip)
            finishValue()
            return .string(token)
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            let range = try number(at: offset)
            finishValue()
            return .number(range)
        case UInt8(ascii: "t"):
            try literal(Self.trueBytes, at: offset)
            finishValue()
            return .literal(.true, JSONByteRange(start: offset, end: cursor.offset))
        case UInt8(ascii: "f"):
            try literal(Self.falseBytes, at: offset)
            finishValue()
            return .literal(.false, JSONByteRange(start: offset, end: cursor.offset))
        case UInt8(ascii: "n"):
            try literal(Self.nullBytes, at: offset)
            finishValue()
            return .literal(.null, JSONByteRange(start: offset, end: cursor.offset))
        default:
            throw .unexpectedByte(byte, offset: offset)
        }
    }

    /// Reads an object key.
    private mutating func key(_ byte: UInt8, at offset: Int, capture: KeyCapture) throws(JSONParseError) -> JSONToken {
        guard byte == UInt8(ascii: "\"") else {
            throw .unexpectedByte(byte, offset: offset)
        }
        let token = try string(at: offset, capture: capture)
        state = .objectColon
        return .key(token)
    }

    /// Pops a container whose closing byte is next and returns its end token.
    private mutating func closeContainer(_ kind: ContainerKind) -> JSONToken {
        cursor.advance()
        stack.removeLast()
        finishValue()
        let end = cursor.offset
        switch kind {
        case .object: return .objectEnd(end: end)
        case .array: return .arrayEnd(end: end)
        }
    }

    /// Moves to the state that follows a complete value.
    private mutating func finishValue() {
        switch stack.last {
        case .none: state = .done
        case .object: state = .objectCommaOrEnd
        case .array: state = .arrayCommaOrEnd
        }
    }

    /// Reads a string token whose opening quote is at `offset`.
    private mutating func string(at offset: Int, capture: KeyCapture) throws(JSONParseError) -> JSONStringToken {
        cursor.advance()
        var scan = StringScan(capture: capture)
        while true {
            let byteOffset = cursor.offset
            guard let byte = try cursor.peek() else {
                throw .unexpectedEnd(offset: byteOffset)
            }
            cursor.advance()
            switch byte {
            case UInt8(ascii: "\""):
                scan.finish()
                return JSONStringToken(
                    range: JSONByteRange(start: offset, end: cursor.offset), form: scan.form, captured: scan.captured)
            case UInt8(ascii: "\\"):
                scan.record(byte)
                try escape(into: &scan, at: byteOffset)
            case 0x00..<0x80:
                scan.plainCharacter(byte)
            default:
                try multibyte(byte, into: &scan)
            }
        }
    }

    /// Reads the escape that follows a backslash.
    private mutating func escape(into scan: inout StringScan, at offset: Int) throws(JSONParseError) {
        guard let byte = try cursor.peek() else {
            throw .unexpectedEnd(offset: cursor.offset)
        }
        cursor.advance()
        scan.record(byte)
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"), UInt8(ascii: "b"), UInt8(ascii: "f"),
            UInt8(ascii: "n"), UInt8(ascii: "r"), UInt8(ascii: "t"):
            scan.simpleEscape()
        case UInt8(ascii: "u"):
            let unit = try hexQuad(into: &scan, escapeOffset: offset)
            scan.unicodeEscape(unit)
        default:
            throw .invalidEscape(offset: offset)
        }
    }

    /// Reads the four hex digits of a `\u` escape.
    private mutating func hexQuad(into scan: inout StringScan, escapeOffset: Int) throws(JSONParseError) -> UInt16 {
        var unit: UInt16 = 0
        for _ in 0..<4 {
            guard let byte = try cursor.peek() else {
                throw .unexpectedEnd(offset: cursor.offset)
            }
            guard let digit = JSONHex.value(of: byte) else {
                throw .invalidEscape(offset: escapeOffset)
            }
            cursor.advance()
            scan.record(byte)
            unit = unit << 4 | UInt16(digit)
        }
        return unit
    }

    /// Validates one UTF-8 sequence whose lead byte has been consumed (Unicode table 3-7).
    ///
    /// On an ill-formed sequence only the maximal valid prefix is consumed, so a following quote or
    /// backslash is never swallowed, and the string is marked repaired.
    private mutating func multibyte(_ lead: UInt8, into scan: inout StringScan) throws(JSONParseError) {
        scan.record(lead)
        guard let shape = UTF8Shape(lead: lead) else {
            scan.invalidSequence()
            return
        }
        var allowed = shape.secondRange
        for _ in 0..<shape.continuationCount {
            guard let byte = try cursor.peek(), allowed.contains(byte) else {
                scan.invalidSequence()
                return
            }
            cursor.advance()
            scan.record(byte)
            allowed = 0x80...0xBF
        }
        scan.validSequence()
    }

    /// Reads a number per the RFC 8259 grammar and returns its byte range.
    private mutating func number(at offset: Int) throws(JSONParseError) -> JSONByteRange {
        if try cursor.peek() == UInt8(ascii: "-") {
            cursor.advance()
        }
        let first = try require(at: cursor.offset)
        switch first {
        case UInt8(ascii: "0"):
            cursor.advance()
        case UInt8(ascii: "1")...UInt8(ascii: "9"):
            try digits()
        default:
            throw .unexpectedByte(first, offset: cursor.offset)
        }
        if try cursor.peek() == UInt8(ascii: ".") {
            cursor.advance()
            try digits()
        }
        if let marker = try cursor.peek(), marker == UInt8(ascii: "e") || marker == UInt8(ascii: "E") {
            cursor.advance()
            if let sign = try cursor.peek(), sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") {
                cursor.advance()
            }
            try digits()
        }
        return JSONByteRange(start: offset, end: cursor.offset)
    }

    /// Consumes a run of decimal digits.
    private mutating func digits() throws(JSONParseError) {
        let start = cursor.offset
        while let byte = try cursor.peek(), (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) {
            cursor.advance()
        }
        guard cursor.offset > start else {
            throw try cursor.peek().map { .unexpectedByte($0, offset: start) } ?? .unexpectedEnd(offset: start)
        }
    }

    /// Consumes an exact literal (`true`, `false`, `null`).
    private mutating func literal(_ bytes: [UInt8], at offset: Int) throws(JSONParseError) {
        for expected in bytes {
            let byteOffset = cursor.offset
            let byte = try require(at: byteOffset)
            guard byte == expected else {
                throw .unexpectedByte(byte, offset: byteOffset)
            }
            cursor.advance()
        }
    }

    /// Consumes `expected` or fails.
    private mutating func expect(_ expected: UInt8, at offset: Int) throws(JSONParseError) {
        let byte = try require(at: offset)
        guard byte == expected else {
            throw .unexpectedByte(byte, offset: offset)
        }
        cursor.advance()
    }

    /// The next byte, failing at the end of input.
    private mutating func require(at offset: Int) throws(JSONParseError) -> UInt8 {
        guard let byte = try cursor.peek() else {
            throw .unexpectedEnd(offset: offset)
        }
        return byte
    }

    /// Skips the four whitespace bytes the grammar allows between tokens.
    private mutating func skipWhitespace() throws(JSONParseError) {
        while let byte = try cursor.peek() {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: cursor.advance()
            default: return
            }
        }
    }

    /// The bytes of `true`.
    private static let trueBytes = Array("true".utf8)
    /// The bytes of `false`.
    private static let falseBytes = Array("false".utf8)
    /// The bytes of `null`.
    private static let nullBytes = Array("null".utf8)
}

/// A container on the tokenizer's stack.
private enum ContainerKind {
    /// An object.
    case object
    /// An array.
    case array
}

/// What the grammar expects next.
private enum TokenizerState {
    /// The top-level value.
    case topValue
    /// A key or `}` right after `{`.
    case objectKeyOrEnd
    /// A key after a comma.
    case objectKey
    /// The colon after a key.
    case objectColon
    /// The value after a colon.
    case objectValue
    /// A comma or `}` after a member.
    case objectCommaOrEnd
    /// A value or `]` right after `[`.
    case arrayValueOrEnd
    /// A value after a comma.
    case arrayValue
    /// A comma or `]` after an element.
    case arrayCommaOrEnd
    /// The top-level value is complete; only whitespace may follow.
    case done
    /// The end token has been returned.
    case finished
}

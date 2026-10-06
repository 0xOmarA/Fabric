package import Foundation

/// A parsed JSON text: its bytes plus a tape that indexes every value (backbone 8.1).
///
/// Parsing walks the bytes once and records one tape entry per value and key, so a `JSONView` reaches
/// any member without materialising anything; strings and numbers are decoded only when asked for, and
/// every value's exact bytes stay available as `RawJSON`. `parse` fails only on broken grammar. Copies
/// share storage, so views into one document are cheap to pass around and to send across tasks.
///
/// ```swift
/// let document = try JSONDocument.parse(Array(#"{"type":"m.room.message"}"#.utf8))
/// let type = try document.root.member("type").string()
/// ```
package struct JSONDocument: Sendable {
    /// The text the tape indexes.
    package let bytes: [UInt8]
    /// One entry per value and key in document order.
    let tape: [TapeEntry]

    /// Parses `bytes`; fails only on grammar (`JSONParseError`).
    package static func parse(_ bytes: [UInt8]) throws(JSONParseError) -> JSONDocument {
        try parse(bytes, tapeEntries: 0)
    }

    /// Parses `bytes` into a tape with room for `tapeEntries` entries reserved up front.
    ///
    /// A caller that already tokenized the text (the stream reader's part boundaries) knows the entry count;
    /// reserving it allocates the tape once at its final size, where growing by doubling would briefly hold
    /// the old and new storage and leave up to half of the last one unused. A count of 0 reserves nothing.
    static func parse(_ bytes: [UInt8], tapeEntries: Int) throws(JSONParseError) -> JSONDocument {
        guard bytes.count <= Int(UInt32.max) else {
            throw .documentTooLarge(byteCount: bytes.count)
        }
        var builder = TapeBuilder(bytes: bytes, reserving: tapeEntries)
        var tokenizer = JSONTokenizer(cursor: ByteCursor(bytes: bytes))
        while true {
            let token = try tokenizer.next()
            switch token {
            case .end:
                return JSONDocument(bytes: bytes, tape: builder.finish())
            case .objectStart, .objectEnd, .arrayStart, .arrayEnd, .key, .string, .number, .literal:
                builder.append(token)
            }
        }
    }

    /// Parses the bytes of `data`.
    package static func parse(_ data: Data) throws(JSONParseError) -> JSONDocument {
        try parse([UInt8](data))
    }

    /// The top-level value.
    package var root: JSONView {
        JSONView(document: self, index: 0)
    }
}

/// One value or key of a parsed document.
struct TapeEntry: Sendable {
    /// What the entry is.
    var kind: TapeKind
    /// Offset of the first byte.
    var start: UInt32
    /// Offset just past the last byte.
    var end: UInt32
    /// Tape index just past this value and everything nested in it.
    var next: UInt32
    /// Members of an object or elements of an array; 0 for scalars.
    var count: UInt32
}

/// The kind of a tape entry; string and object kinds carry their content-defect classification.
enum TapeKind: UInt8, Sendable {
    /// `null`.
    case null
    /// `false`.
    case falseValue
    /// `true`.
    case trueValue
    /// A number; its bytes are the lossless value.
    case number
    /// A string whose raw bytes between the quotes are its value.
    case plainString
    /// A string with escapes and no defects.
    case escapedString
    /// A string with invalid UTF-8 or a lone surrogate escape, repaired to U+FFFD when decoded.
    case repairedString
    /// An object whose keys are distinct.
    case object
    /// An object in which some key occurs more than once.
    case objectWithDuplicateKeys
    /// An array.
    case array
}

/// Builds the tape from tokens.
private struct TapeBuilder {
    /// The document text, for comparing keys.
    private let bytes: [UInt8]
    /// Entries so far.
    private var tape: [TapeEntry] = []
    /// Tape indices of open containers.
    private var open: [Int] = []
    /// Tape indices of the keys of open objects, innermost object's keys last.
    private var keys: [Int] = []
    /// For each open object, where its keys start in `keys`.
    private var keyBases: [Int] = []

    /// Starts building over `bytes`, with room for `entries` tape entries.
    init(bytes: [UInt8], reserving entries: Int) {
        self.bytes = bytes
        tape.reserveCapacity(entries)
    }

    /// Records one token.
    mutating func append(_ token: JSONToken) {
        switch token {
        case .objectStart(let offset):
            countValueInParent()
            open.append(tape.count)
            keyBases.append(keys.count)
            tape.append(TapeEntry(kind: .object, start: UInt32(offset), end: 0, next: 0, count: 0))
        case .arrayStart(let offset):
            countValueInParent()
            open.append(tape.count)
            tape.append(TapeEntry(kind: .array, start: UInt32(offset), end: 0, next: 0, count: 0))
        case .objectEnd(let end):
            let index = close(end: end)
            let base = keyBases.removeLast()
            if TapeKeys.containDuplicates(keys[base...], tape: tape, bytes: bytes) {
                tape[index].kind = .objectWithDuplicateKeys
            }
            keys.removeSubrange(base...)
        case .arrayEnd(let end):
            close(end: end)
        case .key(let token):
            if let parent = open.last {
                tape[parent].count += 1
            }
            keys.append(tape.count)
            appendScalar(Self.stringKind(token.form), token.range)
        case .string(let token):
            countValueInParent()
            appendScalar(Self.stringKind(token.form), token.range)
        case .number(let range):
            countValueInParent()
            appendScalar(.number, range)
        case .literal(let literal, let range):
            countValueInParent()
            switch literal {
            case .true: appendScalar(.trueValue, range)
            case .false: appendScalar(.falseValue, range)
            case .null: appendScalar(.null, range)
            }
        case .end:
            break
        }
    }

    /// The finished tape.
    func finish() -> [TapeEntry] {
        tape
    }

    /// Closes the innermost container and returns its tape index.
    @discardableResult
    private mutating func close(end: Int) -> Int {
        let index = open.removeLast()
        tape[index].end = UInt32(end)
        tape[index].next = UInt32(tape.count)
        return index
    }

    /// Counts an element of an enclosing array (object members are counted at their key).
    private mutating func countValueInParent() {
        guard let parent = open.last, tape[parent].kind == .array else {
            return
        }
        tape[parent].count += 1
    }

    /// Appends a scalar entry.
    private mutating func appendScalar(_ kind: TapeKind, _ range: JSONByteRange) {
        let index = UInt32(tape.count)
        tape.append(TapeEntry(kind: kind, start: UInt32(range.start), end: UInt32(range.end), next: index + 1, count: 0))
    }

    /// The tape kind of a string form.
    private static func stringKind(_ form: JSONStringForm) -> TapeKind {
        switch form {
        case .plain: .plainString
        case .escaped: .escapedString
        case .repaired: .repairedString
        }
    }
}

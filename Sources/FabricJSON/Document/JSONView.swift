/// One value inside a parsed `JSONDocument`, read in place (backbone 8.1, 8.2).
///
/// Typed decoders (`JSONDecodable`) read through views; nothing is copied until a scalar is asked for.
/// Accessors throw `JSONDecodingError` on a type mismatch, so a decoder that expects a string and finds
/// a number reports exactly that, and `Decoded<T>` keeps the item inert instead of failing its batch.
package struct JSONView: Sendable {
    /// The document the view points into.
    package let document: JSONDocument
    /// The tape index of the value.
    let index: Int

    /// Points at the value at tape index `index` of `document`.
    init(document: JSONDocument, index: Int) {
        self.document = document
        self.index = index
    }

    /// The tape entry of the value.
    private var entry: TapeEntry { document.tape[index] }

    /// The JSON type of the value.
    package var kind: JSONKind {
        switch entry.kind {
        case .null: .null
        case .falseValue, .trueValue: .boolean
        case .number: .number
        case .plainString, .escapedString, .repairedString: .string
        case .object, .objectWithDuplicateKeys: .object
        case .array: .array
        }
    }

    /// The exact bytes of the value as received.
    package var raw: RawJSON {
        RawJSON(bytes: Array(document.bytes[Int(entry.start)..<Int(entry.end)]))
    }

    /// The byte length of the value as received.
    package var byteCount: Int { Int(entry.end - entry.start) }

    /// Where the value starts in the document's bytes, for a message that names its line.
    package var byteOffset: Int { Int(entry.start) }

    /// The string value; repaired strings decode with U+FFFD in place of their defects.
    package func string() throws(JSONDecodingError) -> String {
        guard kind == .string else {
            throw mismatch(.string)
        }
        return JSONStringDecoding.string(document.bytes, start: Int(entry.start), end: Int(entry.end), form: entry.stringForm)
    }

    /// Whether the string's raw bytes are its value, needed unescaping, or needed repair.
    package func stringForm() throws(JSONDecodingError) -> JSONStringForm {
        guard kind == .string else {
            throw mismatch(.string)
        }
        return entry.stringForm
    }

    /// The boolean value.
    package func bool() throws(JSONDecodingError) -> Bool {
        switch entry.kind {
        case .trueValue: return true
        case .falseValue: return false
        case .null, .number, .plainString, .escapedString, .repairedString, .object, .objectWithDuplicateKeys, .array:
            throw mismatch(.boolean)
        }
    }

    /// The lossless number value.
    package func number() throws(JSONDecodingError) -> JSONNumber {
        guard kind == .number else {
            throw mismatch(.number)
        }
        return JSONNumber(validatedText: String(decoding: document.bytes[Int(entry.start)..<Int(entry.end)], as: UTF8.self))
    }

    /// The value as a 64-bit integer; fails for fractions, exponents and out-of-range values.
    package func int64() throws(JSONDecodingError) -> Int64 {
        try number().int64()
    }

    /// Whether the value is `null`.
    package var isNull: Bool { entry.kind == .null }

    /// Members or elements of a container; 0 for scalars.
    package var count: Int { Int(entry.count) }

    /// Whether an object's keys are distinct (`JSONKeyUniqueness.duplicated` marks the object, 8.1).
    package func keyUniqueness() throws(JSONDecodingError) -> JSONKeyUniqueness {
        switch entry.kind {
        case .object: return .unique
        case .objectWithDuplicateKeys: return .duplicated
        case .null, .falseValue, .trueValue, .number, .plainString, .escapedString, .repairedString, .array:
            throw mismatch(.object)
        }
    }

    /// The member named `key`; `nil` when the object has no such key. With duplicate keys the last
    /// occurrence wins, as in most JSON readers. Non-objects have no members.
    package subscript(key: JSONKey) -> JSONView? {
        guard kind == .object else {
            return nil
        }
        let tape = document.tape
        let bytes = document.bytes
        var found: JSONView?
        var position = index + 1
        for _ in 0..<count {
            if TapeKeys.matches(tape[position], key: key, bytes: bytes) {
                found = JSONView(document: document, index: position + 1)
                if entry.kind == .object {
                    return found
                }
            }
            position = Int(tape[position + 1].next)
        }
        return found
    }

    /// The member named `key`, failing with `missingKey` when absent or the value is not an object.
    package func member(_ key: JSONKey) throws(JSONDecodingError) -> JSONView {
        guard kind == .object else {
            throw mismatch(.object)
        }
        guard let value = self[key] else {
            throw JSONDecodingError(.missingKey(key))
        }
        return value
    }

    /// An object's members in document order, duplicates included.
    package func members() throws(JSONDecodingError) -> [JSONMember] {
        guard kind == .object else {
            throw mismatch(.object)
        }
        let tape = document.tape
        var position = index + 1
        return (0..<count).map { _ in
            let key = JSONKey(
                JSONStringDecoding.string(
                    document.bytes, start: Int(tape[position].start), end: Int(tape[position].end),
                    form: tape[position].stringForm))
            let member = JSONMember(key: key, value: JSONView(document: document, index: position + 1))
            position = Int(tape[position + 1].next)
            return member
        }
    }

    /// An array's elements in order.
    package func elements() throws(JSONDecodingError) -> [JSONView] {
        guard kind == .array else {
            throw mismatch(.array)
        }
        let tape = document.tape
        var position = index + 1
        return (0..<count).map { _ in
            let element = JSONView(document: document, index: position)
            position = Int(tape[position].next)
            return element
        }
    }

    /// Materialises the value; nesting deeper than `JSONValue.maximumDepth` fails (8.1).
    package func value() throws(JSONDecodingError) -> JSONValue {
        try value(depth: 0)
    }

    /// Decodes the value as `T`.
    package func decode<T: JSONDecodable>(_ type: T.Type) throws(JSONDecodingError) -> T {
        try T(json: self)
    }

    /// Decodes the member `key` as `T`, prefixing the member's name to any error path.
    package func decode<T: JSONDecodable>(_ type: T.Type, at key: JSONKey) throws(JSONDecodingError) -> T {
        do {
            return try T(json: try member(key))
        } catch {
            throw error.prefixed(with: .key(key))
        }
    }

    /// Decodes the member `key` as `T` when present; `nil` when the key is absent.
    package func decodeIfPresent<T: JSONDecodable>(_ type: T.Type, at key: JSONKey) throws(JSONDecodingError) -> T? {
        guard let value = self[key] else {
            return nil
        }
        do {
            return try T(json: value)
        } catch {
            throw error.prefixed(with: .key(key))
        }
    }

    /// Decodes an array element by element; a bad element never affects the others (8.2).
    package func decodeEach<T: JSONDecodable>(_ type: T.Type) throws(JSONDecodingError) -> [Decoded<T>] {
        try elements().map { Decoded<T>.decode(from: $0) }
    }

    /// Materialises with the depth so far.
    private func value(depth: Int) throws(JSONDecodingError) -> JSONValue {
        guard depth <= JSONValue.maximumDepth else {
            throw JSONDecodingError(.depthLimitExceeded)
        }
        switch entry.kind {
        case .null:
            return .null
        case .falseValue:
            return .bool(false)
        case .trueValue:
            return .bool(true)
        case .number:
            return .number(try number())
        case .plainString, .escapedString, .repairedString:
            return .string(try string())
        case .array:
            var values: [JSONValue] = []
            values.reserveCapacity(count)
            for (offset, element) in try elements().enumerated() {
                do {
                    values.append(try element.value(depth: depth + 1))
                } catch {
                    throw error.prefixed(with: .index(offset))
                }
            }
            return .array(values)
        case .object, .objectWithDuplicateKeys:
            var collected: [JSONObject.Member] = []
            collected.reserveCapacity(count)
            for member in try members() {
                do {
                    collected.append(JSONObject.Member(key: member.key, value: try member.value.value(depth: depth + 1)))
                } catch {
                    throw error.prefixed(with: .key(member.key))
                }
            }
            return .object(JSONObject(members: collected))
        }
    }

    /// A type-mismatch error for this value.
    private func mismatch(_ expected: JSONKind) -> JSONDecodingError {
        JSONDecodingError(.typeMismatch(expected: expected, found: kind))
    }
}

/// One member of an object view.
package struct JSONMember: Sendable {
    /// The decoded key.
    package let key: JSONKey
    /// The value.
    package let value: JSONView
}

/// The six JSON types.
package enum JSONKind: Sendable, Hashable {
    /// `null`.
    case null
    /// `true` or `false`.
    case boolean
    /// A number.
    case number
    /// A string.
    case string
    /// An array.
    case array
    /// An object.
    case object
}

/// Whether an object's keys are distinct.
package enum JSONKeyUniqueness: Sendable, Equatable {
    /// Every key occurs once.
    case unique
    /// Some key occurs more than once; signature verification refuses such objects (8.4).
    case duplicated
}

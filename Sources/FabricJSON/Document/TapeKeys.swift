/// Key comparison over a tape: byte-exact on decoded key values (backbone 8.1, 8.5).
///
/// `"a"` and `"\u0061"` are the same key; `"é"` (U+00E9) and `"é"` (U+0065 U+0301) are different keys,
/// although Swift's `String` would call them equal.
enum TapeKeys {
    /// Objects with at most this many keys are checked pairwise without allocating.
    private static let pairwiseLimit = 16

    /// Whether any decoded key occurs more than once among `keys` (tape indices of key entries).
    static func containDuplicates(_ keys: ArraySlice<Int>, tape: [TapeEntry], bytes: [UInt8]) -> Bool {
        guard keys.count > 1 else {
            return false
        }
        guard keys.count > pairwiseLimit else {
            return keys.indices.contains { first in
                keys[(first + 1)...].contains { equal(tape[keys[first]], tape[$0], bytes: bytes) }
            }
        }
        var seen: Set<[UInt8]> = []
        return keys.contains { !seen.insert(decodedKey(tape[$0], bytes: bytes)).inserted }
    }

    /// Whether two key entries decode to the same bytes.
    static func equal(_ lhs: TapeEntry, _ rhs: TapeEntry, bytes: [UInt8]) -> Bool {
        switch (lhs.kind, rhs.kind) {
        case (.plainString, .plainString):
            bytes[(Int(lhs.start) + 1)..<(Int(lhs.end) - 1)].elementsEqual(bytes[(Int(rhs.start) + 1)..<(Int(rhs.end) - 1)])
        default:
            decodedKey(lhs, bytes: bytes) == decodedKey(rhs, bytes: bytes)
        }
    }

    /// Whether a key entry decodes to `key`.
    static func matches(_ entry: TapeEntry, key: JSONKey, bytes: [UInt8]) -> Bool {
        switch entry.kind {
        case .plainString:
            bytes[(Int(entry.start) + 1)..<(Int(entry.end) - 1)].elementsEqual(key.rawValue.utf8)
        default:
            decodedKey(entry, bytes: bytes).elementsEqual(key.rawValue.utf8)
        }
    }

    /// The decoded UTF-8 bytes of a key entry.
    static func decodedKey(_ entry: TapeEntry, bytes: [UInt8]) -> [UInt8] {
        JSONStringDecoding.valueBytes(bytes, start: Int(entry.start), end: Int(entry.end), form: entry.stringForm)
    }
}

/// The string form recorded in a string entry's kind.
extension TapeEntry {
    /// The string form of a string or key entry (`.plain` for other kinds, which never reach it).
    var stringForm: JSONStringForm {
        switch kind {
        case .escapedString: .escaped
        case .repairedString: .repaired
        case .plainString, .null, .falseValue, .trueValue, .number, .object, .objectWithDuplicateKeys, .array: .plain
        }
    }
}

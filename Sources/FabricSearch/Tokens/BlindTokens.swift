internal import FabricCore
package import FabricStore

/// One keyed hash as stored in `search_fts` and matched by queries: `HMAC-SHA256(searchKey, kindTag ‖ token)`
/// truncated to 6 bytes and written as 10 lowercase base32 characters (`a-z2-7`), which FTS5's `ascii` tokenizer
/// keeps as one term (DC 14.3).
///
/// Collisions (48 bits) only add false candidates, which the post-filter removes; they never hide a match.
package struct BlindToken: Sendable, Hashable, Comparable {
    /// The 10 base32 characters.
    package let text: String

    /// The token of a 6-byte truncated code.
    init(code: [UInt8]) {
        text = Base32.lowercase(code)
    }

    /// The token as an FTS5 string literal; the alphabet holds no quote, so no escaping is needed.
    var quoted: String { "\"\(text)\"" }

    /// Orders by text, for deterministic token lists.
    package static func < (lhs: BlindToken, rhs: BlindToken) -> Bool { lhs.text < rhs.text }
}

/// Hashes plaintext tokens under the store's search key (`derivedKey(.searchIndex)`, DC 14.3).
///
/// Built once per transaction, query or job chunk from the key the snapshot or transaction derives; the key
/// stays inside FabricStore and only truncated codes come out.
///
/// ```swift
/// let blind = try BlindTokenizer(key: txn.derivedKey(.searchIndex))
/// let row = blind.documentTokens(of: tokens, room: room)
/// ```
struct BlindTokenizer: Sendable {
    /// The truncated code length in bytes.
    static let codeLength = 6

    /// The search key.
    let key: DerivedKey

    /// The blind tokens of `tokens`, in token order.
    func hash(_ tokens: [SearchToken]) -> [BlindToken] {
        key.truncatedCodes(for: tokens.map(\.message), length: Self.codeLength).map(BlindToken.init(code:))
    }

    /// The room token every document of `room` carries, so a scoped query intersects inside FTS5 (attack
    /// R2-PERFORMANCE-05).
    func roomToken(_ room: RoomId) -> BlindToken {
        let token = SearchToken(kind: .room, bytes: Array(room.rawValue.utf8))
        return BlindToken(code: key.truncatedCode(for: token.message, length: Self.codeLength))
    }

    /// The `tokens` column of one document: its distinct tokens and its room token, space-separated in a
    /// stable order.
    func documentColumn(of tokens: Set<SearchToken>, room: RoomId) -> String {
        let hashed = Set(hash(Array(tokens))).union([roomToken(room)])
        return hashed.sorted().map(\.text).joined(separator: " ")
    }
}

/// RFC 4648 base32 in lower case without padding, the alphabet FTS5's `ascii` tokenizer reads as one word.
enum Base32 {
    /// `a-z` then `2-7`.
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)

    /// The characters of `bytes`, five bits per character, the last character zero-padded.
    static func lowercase(_ bytes: [UInt8]) -> String {
        var output: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 0x1F)])
            }
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bits)) & 0x1F)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}

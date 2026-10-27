package import FabricJSON

/// A homeserver name: `hostname [":" port]` with a DNS name, an IPv4 literal or a bracketed IPv6 literal
/// (spec appendices, "Server Name"). Case-sensitive, compared by bytes.
package struct ServerName: ByteIdentified, JSONCodable {
    /// The server name text.
    package let rawValue: String

    /// Validates a server name.
    package init(_ rawValue: String) throws(IdentifierError) {
        guard ServerNameGrammar.matches(Array(rawValue.utf8)) else {
            throw .invalidServerName
        }
        self.rawValue = rawValue
    }

    /// The grammar's `hostname`: the name without its `:port`, a bracketed IPv6 literal kept whole (`[::1]:8448`
    /// gives `[::1]`). The spec reaches the `.well-known` documents (`client`, `support`) on this hostname, never on
    /// the server name's port, which is usually the federation port.
    package var hostname: String {
        let bytes = Array(rawValue.utf8)
        let end: Int
        if bytes.first == UInt8(ascii: "["), let close = bytes.firstIndex(of: UInt8(ascii: "]")) {
            end = bytes.index(after: close)
        } else {
            end = bytes.firstIndex(of: UInt8(ascii: ":")) ?? bytes.endIndex
        }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    /// Decodes a server name from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "serverName") { text throws(IdentifierError) in try ServerName(text) }
    }
}

/// The server-name grammar over bytes.
enum ServerNameGrammar {
    /// Whether `bytes` is a valid server name.
    static func matches(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else {
            return false
        }
        if bytes.first == UInt8(ascii: "[") {
            guard let close = bytes.firstIndex(of: UInt8(ascii: "]")) else {
                return false
            }
            let address = bytes[1..<close]
            return (2...45).contains(address.count) && address.allSatisfy(isIPv6Character)
                && validPort(bytes[(close + 1)...])
        }
        let colon = bytes.firstIndex(of: UInt8(ascii: ":")) ?? bytes.endIndex
        let host = bytes[..<colon]
        return (1...255).contains(host.count) && host.allSatisfy(isDNSCharacter) && validPort(bytes[colon...])
    }

    /// An empty suffix, or `:` followed by one to five digits.
    private static func validPort(_ suffix: ArraySlice<UInt8>) -> Bool {
        guard let first = suffix.first else {
            return true
        }
        let digits = suffix.dropFirst()
        return first == UInt8(ascii: ":") && (1...5).contains(digits.count) && digits.allSatisfy(isDigit)
    }

    /// `DIGIT / ALPHA / "-" / "."` (IPv4 literals are a subset).
    private static func isDNSCharacter(_ byte: UInt8) -> Bool {
        isDigit(byte) || isAlpha(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".")
    }

    /// `DIGIT / A-F / a-f / ":" / "."`.
    private static func isIPv6Character(_ byte: UInt8) -> Bool {
        isDigit(byte) || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(byte)
            || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte) || byte == UInt8(ascii: ":") || byte == UInt8(ascii: ".")
    }

    /// An ASCII digit.
    static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    /// An ASCII letter.
    static func isAlpha(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    }
}

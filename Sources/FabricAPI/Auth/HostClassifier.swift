internal import Foundation

/// Whether a host name stays on the local network, as the system's own address parser reads the host.
///
/// Local is `localhost` and `.localhost` and `.local` names, and an address literal in a loopback, private or
/// link-local range: IPv4 `127/8`, `10/8`, `172.16/12`, `192.168/16` and `169.254/16` (RFC 1122, RFC 1918, RFC
/// 3927), IPv6 `::1`, `fc00::/7` and `fe80::/10` (RFC 4291, RFC 4193), and an IPv4-mapped IPv6 address
/// (`::ffff:a.b.c.d`) whose IPv4 address is local. Every spelling the system's numeric parser accepts is read the way
/// it reads it (`getaddrinfo` with `AI_NUMERICHOST` on macOS): IPv4 with fewer than four parts (`127.1`), hexadecimal
/// parts (`0x7f.0.0.1`), one whole number (`2130706433`), leading zeros as decimal (`0177.0.0.1` is 177.0.0.1, a
/// public address, never octal 127); IPv6 with `::` anywhere, a dotted IPv4 tail and a zone (`fe80::1%en0`). Anything
/// it cannot read as one of those is not local, so a doubtful host gets `https` or nothing, never plain `http`.
enum HostClassifier {
    /// Whether `host`, as `URLComponents` gives it, is local.
    static func isLocal(host: String) -> Bool {
        let lowered = host.lowercased()
        if lowered == "localhost" || lowered.hasSuffix(".localhost") || lowered.hasSuffix(".local") {
            return true
        }
        if let address = IPv4Literal(lowered) {
            return address.isLocal
        }
        let bracketless = lowered.hasPrefix("[") && lowered.hasSuffix("]") ? String(lowered.dropFirst().dropLast()) : lowered
        return IPv6Literal(bracketless)?.isLocal ?? false
    }
}

/// An IPv4 address literal in the forms the system's numeric parser accepts.
struct IPv4Literal: Equatable {
    /// The four bytes, most significant first.
    let bytes: [UInt8]

    /// The address `text` spells, or nil when it is not an IPv4 literal: one to four parts separated by dots, each
    /// decimal (leading zeros allowed, still decimal) or `0x` hexadecimal; the last part fills the bytes the others
    /// leave, so it may exceed 255 when there are fewer than four parts.
    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt32] = []
        for part in parts {
            guard let value = Self.value(of: part) else { return nil }
            values.append(value)
        }
        guard let last = values.last, values.dropLast().allSatisfy({ $0 <= 255 }) else { return nil }
        let lastBytes = 4 - (values.count - 1)
        guard lastBytes == 4 || last < UInt32(1) << (8 * UInt32(lastBytes)) else { return nil }
        let leading = values.dropLast().map { UInt8($0) }
        let trailing = (0..<lastBytes).map { index in UInt8(truncatingIfNeeded: last >> (8 * UInt32(lastBytes - 1 - index))) }
        bytes = leading + trailing
    }

    /// The four bytes as they are.
    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The value of one part: `0x` and at least one hexadecimal digit, or at least one decimal digit; nil when it
    /// is neither or does not fit 32 bits.
    private static func value(of part: Substring) -> UInt32? {
        if part.hasPrefix("0x") {
            let digits = part.dropFirst(2)
            guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit) else { return nil }
            return UInt32(digits, radix: 16)
        }
        guard !part.isEmpty, part.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return UInt32(part, radix: 10)
    }

    /// Loopback `127/8`, private `10/8`, `172.16/12` and `192.168/16`, link-local `169.254/16`.
    var isLocal: Bool {
        switch (bytes[0], bytes[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): true
        case (172, let second): (16...31).contains(second)
        default: false
        }
    }
}

/// An IPv6 address literal (RFC 4291 section 2.2), with an optional zone after `%`.
struct IPv6Literal: Equatable {
    /// The sixteen bytes, most significant first.
    let bytes: [UInt8]

    /// The address `text` spells, or nil when it is not an IPv6 literal: groups of one to four hexadecimal digits
    /// separated by colons, at most one `::` standing for one or more zero groups, optionally ending in a dotted
    /// IPv4 address of four decimal parts, then an optional zone (`%en0`, or `%25en0` as a URL writes it).
    init?(_ text: String) {
        let address = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard address.contains(":") else { return nil }
        let halves = address.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        guard let head = Self.groups(halves[0], allowsIPv4Tail: halves.count == 1),
            let tail = halves.count == 2 ? Self.groups(halves[1], allowsIPv4Tail: true) : []
        else { return nil }
        let missing = 8 - head.count - tail.count
        guard halves.count == 2 ? missing >= 1 : missing == 0 else { return nil }
        let groups = head + Array(repeating: 0, count: halves.count == 2 ? missing : 0) + tail
        bytes = groups.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    /// The 16-bit groups of one side of `::`, an empty side giving none; a dotted IPv4 address at the very end counts
    /// as two groups when `allowsIPv4Tail`.
    private static func groups(_ text: String, allowsIPv4Tail: Bool) -> [UInt16]? {
        guard !text.isEmpty else { return [] }
        let pieces = text.split(separator: ":", omittingEmptySubsequences: false)
        var groups: [UInt16] = []
        for (index, piece) in pieces.enumerated() {
            if index == pieces.count - 1, allowsIPv4Tail, piece.contains(".") {
                let parts = piece.split(separator: ".", omittingEmptySubsequences: false)
                let octets = parts.compactMap { part -> UInt16? in
                    guard (1...3).contains(part.count), part.allSatisfy({ ("0"..."9").contains($0) }), let value = UInt16(part),
                        value <= 255
                    else { return nil }
                    return value
                }
                guard parts.count == 4, octets.count == 4 else { return nil }
                groups += [octets[0] << 8 | octets[1], octets[2] << 8 | octets[3]]
                continue
            }
            guard (1...4).contains(piece.count), piece.allSatisfy(\.isHexDigit), let group = UInt16(piece, radix: 16) else {
                return nil
            }
            groups.append(group)
        }
        return groups.count <= 8 ? groups : nil
    }

    /// Loopback `::1`, unique-local `fc00::/7`, link-local `fe80::/10`, or IPv4-mapped `::ffff:0:0/96` with a local
    /// IPv4 address.
    var isLocal: Bool {
        if bytes == Array(repeating: 0, count: 15) + [1] {
            return true
        }
        if bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) {
            return true
        }
        if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return IPv4Literal(bytes: Array(bytes.suffix(4))).isLocal
        }
        return false
    }
}

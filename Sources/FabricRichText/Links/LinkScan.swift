internal import FabricCore

/// One left-to-right scan of a text by the rules of `LinkScanner`.
struct LinkScan {
    /// The scanned text.
    let text: String
    let scalars: [Unicode.Scalar]
    /// The string index of each scalar, plus the end index.
    let indices: [String.Index]
    /// How many scalars the scan has read so far, every rule's reads counted: the work a scan does, which stays
    /// within a small multiple of the text's length because the scan is linear (C98).
    let reads = ScalarReads()

    init(_ text: String) {
        self.text = text
        scalars = Array(text.unicodeScalars)
        indices = Array(text.unicodeScalars.indices) + [text.endIndex]
    }

    /// The scalar at `position`, counted as one read.
    private func scalar(_ position: Int) -> Unicode.Scalar {
        reads.count &+= 1
        return scalars[position]
    }

    /// Finds every match.
    func run() -> [LinkMatch] {
        var found: [LinkMatch] = []
        var position = 0
        while position < scalars.count {
            guard isBoundary(before: position), let match = match(at: position) else {
                position += 1
                continue
            }
            found.append(LinkMatch(range: indices[match.start]..<indices[match.end], kind: match.kind))
            position = match.end
        }
        return found
    }

    /// A match found at a scalar position.
    private struct Found {
        /// The first scalar.
        let start: Int
        /// The scalar after the last.
        let end: Int
        let kind: LinkMatchKind
    }

    /// The match that starts at `position`, if any.
    private func match(at position: Int) -> Found? {
        switch scalar(position) {
        case "h", "H":
            return webURL(at: position)
        case "w", "W":
            return wwwURL(at: position)
        case "m", "M":
            return mailtoOrMatrixURI(at: position)
        case "@":
            return roomNotification(at: position) ?? identifier(at: position, sigil: "@")
        case "#", "!":
            return identifier(at: position, sigil: scalar(position))
        default:
            return nil
        }
    }

    /// `http://` or `https://` followed by URL characters; a matrix.to permalink is a mention.
    private func webURL(at position: Int) -> Found? {
        guard hasPrefix(Self.https, at: position) || hasPrefix(Self.http, at: position) else {
            return nil
        }
        let end = urlEnd(from: position)
        let candidate = string(position, end)
        if let target = MentionTarget.fromLink(candidate) {
            return Found(start: position, end: end, kind: .mention(target))
        }
        guard let url = try? LinkURL(candidate), url.rawValue.utf8.count > "https://".utf8.count else {
            return nil
        }
        return Found(start: position, end: end, kind: .link(url))
    }

    /// `www.` followed by a host, linked as `https://`.
    private func wwwURL(at position: Int) -> Found? {
        let host = position + Self.www.count
        guard hasPrefix(Self.www, at: position), host < scalars.count, Self.isHostScalar(scalar(host)) else {
            return nil
        }
        let end = urlEnd(from: position)
        guard let url = try? LinkURL("https://" + string(position, end)) else {
            return nil
        }
        return Found(start: position, end: end, kind: .link(url))
    }

    /// `mailto:` followed by an address, or a `matrix:` URI that names a user, room or event.
    private func mailtoOrMatrixURI(at position: Int) -> Found? {
        if hasPrefix(Self.mailto, at: position) {
            let end = urlEnd(from: position)
            guard end > position + Self.mailto.count, let url = try? LinkURL(string(position, end)) else {
                return nil
            }
            return Found(start: position, end: end, kind: .link(url))
        }
        guard hasPrefix(Self.matrix, at: position) else {
            return nil
        }
        let end = urlEnd(from: position)
        guard let link = MatrixLink.parse(string(position, end)) else {
            return nil
        }
        return Found(start: position, end: end, kind: .mention(link.target, action: link.action))
    }

    /// `@room` followed by something that cannot continue an identifier.
    private func roomNotification(at position: Int) -> Found? {
        let end = position + Self.roomNotification.count
        guard hasPrefix(Self.roomNotification, at: position),
            end == scalars.count || !(ScalarClass.isWord(scalar(end)) || scalar(end) == ":")
        else {
            return nil
        }
        return Found(start: position, end: end, kind: .mention(.roomNotification))
    }

    /// `@localpart:server`, `#alias:server` or `!opaque:server`, validated by the identifier types.
    private func identifier(at position: Int, sigil: Unicode.Scalar) -> Found? {
        var cursor = position + 1
        let grammar: LocalpartGrammar = sigil == "#" ? .alias : .userOrRoom
        while cursor < scalars.count, grammar.accepts(scalar(cursor)) {
            cursor += 1
        }
        guard cursor > position + 1, cursor < scalars.count, scalar(cursor) == ":" else {
            return nil
        }
        let serverStart = cursor + 1
        var end = serverEnd(from: serverStart)
        while end > serverStart, scalar(end - 1) == "." || scalar(end - 1) == "-" {
            end -= 1
        }
        guard end > serverStart, !continuesIdentifier(at: end) else {
            return nil
        }
        let candidate = string(position, end)
        let target: MentionTarget? =
            switch sigil {
            case "@": (try? UserId(candidate)).map(MentionTarget.user)
            case "#": (try? RoomAlias(candidate)).map { .room(.alias($0), via: []) }
            default: (try? RoomId(candidate)).map { .room(.id($0), via: []) }
            }
        return target.map { Found(start: position, end: end, kind: .mention($0)) }
    }

    /// The end of a server name starting at `start`: a DNS name or IPv4 literal, or a bracketed IPv6
    /// literal, then an optional port.
    private func serverEnd(from start: Int) -> Int {
        var cursor = start
        if cursor < scalars.count, scalar(cursor) == "[" {
            while cursor < scalars.count, scalar(cursor) != "]", Self.isIPv6Scalar(scalar(cursor)) || scalar(cursor) == "[" {
                cursor += 1
            }
            guard cursor < scalars.count, scalar(cursor) == "]" else {
                return start
            }
            cursor += 1
        } else {
            while cursor < scalars.count, Self.isHostScalar(scalar(cursor)) {
                cursor += 1
            }
        }
        if cursor + 1 < scalars.count, scalar(cursor) == ":", Self.isDigit(scalar(cursor + 1)) {
            cursor += 1
            while cursor < scalars.count, Self.isDigit(scalar(cursor)) {
                cursor += 1
            }
        }
        return cursor
    }

    /// The end of a URL starting at `start`: up to whitespace, `<`, `>`, `"` or a control character, then
    /// trailing punctuation, unbalanced closing brackets and an unbalanced `'` are trimmed.
    private func urlEnd(from start: Int) -> Int {
        var end = start
        var counts = BracketCounts()
        // In an angle-bracketed reference, a pipe begins a label. It never belongs
        // to the address, including when the message has no formatting.
        let bracketed = start > 0 && scalar(start - 1) == "<"
        while end < scalars.count {
            let current = scalar(end)
            if Self.endsURL(current) || (bracketed && current == "|") { break }
            counts.add(current, by: 1)
            end += 1
        }
        while end > start, counts.trims(scalar(end - 1)) {
            counts.add(scalar(end - 1), by: -1)
            end -= 1
        }
        return end
    }

    /// Counts of the brackets and quotes in a URL candidate, kept up to date while its end is trimmed so
    /// trimming stays linear.
    private struct BracketCounts {
        /// Occurrences per scalar value of `(`, `)`, `[`, `]`, `{`, `}` and `'`.
        private var counts: [UInt32: Int] = [:]

        /// Adds `delta` occurrences of `scalar` when it is counted.
        mutating func add(_ scalar: Unicode.Scalar, by delta: Int) {
            if "()[]{}'".unicodeScalars.contains(scalar) {
                counts[scalar.value, default: 0] += delta
            }
        }

        /// Whether a URL ending in `last` loses it: trailing punctuation, a closing bracket without its
        /// opening, or an unpaired `'`.
        func trims(_ last: Unicode.Scalar) -> Bool {
            switch last {
            case ".", ",", ":", ";", "!", "?": true
            case ")": count("(") < count(")")
            case "]": count("[") < count("]")
            case "}": count("{") < count("}")
            case "'": !count("'").isMultiple(of: 2)
            default: false
            }
        }

        /// The occurrences of `scalar`.
        private func count(_ scalar: Unicode.Scalar) -> Int {
            counts[scalar.value, default: 0]
        }
    }

    /// Whether the scalars at `position` spell `prefix` (lower-case ASCII), ignoring ASCII case.
    private func hasPrefix(_ prefix: [Unicode.Scalar], at position: Int) -> Bool {
        guard position + prefix.count <= scalars.count else {
            return false
        }
        return prefix.indices.allSatisfy { Self.lowercased(scalar(position + $0)) == prefix[$0] }
    }

    /// `https://`.
    private static let https = Array("https://".unicodeScalars)
    /// `http://`.
    private static let http = Array("http://".unicodeScalars)
    /// `www.`.
    private static let www = Array("www.".unicodeScalars)
    /// `mailto:`.
    private static let mailto = Array("mailto:".unicodeScalars)
    /// `matrix:`.
    private static let matrix = Array("matrix:".unicodeScalars)
    /// `@room`.
    private static let roomNotification = Array(MentionTarget.roomNotificationText.unicodeScalars)

    /// Which characters a localpart may hold.
    private enum LocalpartGrammar {
        /// User IDs and room IDs: `a-z A-Z 0-9 . _ = - / +`.
        case userOrRoom
        /// Aliases: the same, plus any letter or digit.
        case alias

        /// Whether `scalar` may appear in the localpart.
        func accepts(_ scalar: Unicode.Scalar) -> Bool {
            guard scalar.isASCII else {
                switch self {
                case .userOrRoom: return false
                case .alias: return ScalarClass.isWord(scalar)
                }
            }
            return HTMLBytes.isASCIIAlphanumeric(UInt8(scalar.value)) || "._=-/+".unicodeScalars.contains(scalar)
        }
    }

    /// Whether the scalar at `position`, right after an identifier, would continue it: a letter, a digit or a
    /// sigil. Such an identifier is not matched, so the decision never depends on where the text happens to
    /// be split (the text after a match is scanned on its own when the document is parsed again, and a match
    /// could start there).
    private func continuesIdentifier(at position: Int) -> Bool {
        guard position < scalars.count else {
            return false
        }
        let next = scalar(position)
        return ScalarClass.isWord(next) || next == "@" || next == "#" || next == "!"
    }

    /// Whether a match may start at `position`: the previous scalar is not an ASCII letter or digit (so text
    /// in scripts written without spaces, such as Japanese, still links) and does not continue a URL or an
    /// identifier.
    private func isBoundary(before position: Int) -> Bool {
        guard position > 0 else {
            return true
        }
        let previous = scalar(position - 1)
        let continuesASCIIWord = previous.isASCII && HTMLBytes.isASCIIAlphanumeric(UInt8(previous.value))
        return !continuesASCIIWord && !"/.@-_+:#!$%&=~".unicodeScalars.contains(previous)
    }

    /// The text of the scalars from `start` to `end`.
    private func string(_ start: Int, _ end: Int) -> String {
        String(text[indices[start]..<indices[end]])
    }

    /// The Unicode `White_Space` characters, listed so the result does not depend on the OS's tables.
    private static let whitespace: Set<UInt32> = [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005,
        0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ]

    private static func endsURL(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F || whitespace.contains(scalar.value) || scalar == "<" || scalar == ">"
            || scalar == "\""
    }

    /// A character of a DNS name or IPv4 literal.
    private static func isHostScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (HTMLBytes.isASCIIAlphanumeric(UInt8(scalar.value)) || scalar == "-" || scalar == ".")
    }

    /// A character of an IPv6 literal.
    private static func isIPv6Scalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (HTMLBytes.hexValue(UInt8(scalar.value)) != nil || scalar == ":" || scalar == ".")
    }

    /// `0-9`.
    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && HTMLBytes.isASCIIDigit(UInt8(scalar.value))
    }

    /// The scalar with ASCII `A-Z` lower-cased.
    private static func lowercased(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        scalar.isASCII ? Unicode.Scalar(HTMLBytes.asciiLowercased(UInt8(scalar.value))) : scalar
    }
}

/// The count of scalar reads of one scan, shared by the scan's copies.
final class ScalarReads {
    /// The reads so far.
    var count = 0
}

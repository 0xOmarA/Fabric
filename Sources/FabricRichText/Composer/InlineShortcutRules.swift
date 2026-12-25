/// The matching of one inline shortcut at the caret, over the UTF-16 units of the paragraph.
///
/// The search for an opening delimiter looks back at most `window` units from the caret, so a keystroke costs
/// a bounded amount of work however long the paragraph is (ES-B5), and a 100 KB paragraph of delimiters cannot
/// make the composer quadratic (C98).
struct InlineShortcutRules {
    /// How far back the opening delimiter is searched, in UTF-16 units.
    static let window = 512

    /// The paragraph's UTF-16 units.
    private let units: [UInt16]
    /// The offset just after the typed character.
    private let caret: Int
    /// The first offset the search looks at.
    private let floor: Int
    /// Ranges no delimiter may touch: the caller's pills and code spans, and the URLs and identifiers found in
    /// the window.
    private let opaque: [Range<Int>]
    /// What single marks mean.
    private let marks: InlineMarks

    /// Rules for the character typed before `caret` in `paragraph`.
    init(paragraph: String, caret: Int, opaque: [Range<Int>], marks: InlineMarks = .slack) {
        self.marks = marks
        let units = Array(paragraph.utf16)
        let clampedCaret = min(max(caret, 0), units.count)
        let floor = max(0, clampedCaret - Self.window)
        self.units = units
        self.caret = clampedCaret
        self.floor = floor
        let windowText = String(decoding: units[floor..<min(units.count, clampedCaret + 1)], as: UTF16.self)
        let scanned = LinkScanner.matches(in: windowText).map { match in
            let start = windowText.utf16.distance(from: windowText.startIndex, to: match.range.lowerBound)
            let end = windowText.utf16.distance(from: windowText.startIndex, to: match.range.upperBound)
            return (floor + start)..<(floor + end)
        }
        self.opaque = opaque + scanned
    }

    /// The shortcut the typed character completes, if any.
    func match() -> InlineShortcutResult {
        guard caret > 0 else {
            return .literal
        }
        let typed = units[caret - 1]
        let previous = caret >= 2 ? units[caret - 2] : nil
        let shortcut: InlineShortcut? =
            switch typed {
            case UInt16(UInt8(ascii: "*")):
                if caret >= 3, previous == typed, units[caret - 3] == typed {
                    delimited(length: 3, style: .bold)
                } else if previous == typed {
                    delimited(length: 2, style: .bold)
                } else {
                    delimited(length: 1, style: marks == .slack ? .bold : .italic)
                }
            case UInt16(UInt8(ascii: "_")):
                previous == UInt16(UInt8(ascii: "_")) ? nil : delimited(length: 1, style: .italic)
            case UInt16(UInt8(ascii: "~")):
                previous == UInt16(UInt8(ascii: "~")) ? delimited(length: 2, style: .strikethrough) : marks == .slack ? delimited(length: 1, style: .strikethrough) : nil
            case UInt16(UInt8(ascii: "`")):
                delimited(length: 1, style: .code)
            case UInt16(UInt8(ascii: ")")):
                link()
            case UInt16(UInt8(ascii: ">")):
                marks == .slack ? labelledLink() : nil
            default:
                nil
            }
        return shortcut.map(InlineShortcutResult.format) ?? .literal
    }

    /// `dd x dd` or `d x d` where `d` is the typed character: the closing delimiter ends at the caret, the
    /// nearest valid opening wins, and both sit at word boundaries.
    private func delimited(length: Int, style: InlineStyle) -> InlineShortcut? {
        let delimiter = units[caret - 1]
        let closing = (caret - length)..<caret
        guard closing.lowerBound > floor, isClear(closing), units[closing].allSatisfy({ $0 == delimiter }),
            !isSpace(closing.lowerBound - 1), unit(at: closing.lowerBound - 1) != delimiter,
            !isWord(caret), unit(at: caret) != delimiter, !isWildcard(closing, opening: false)
        else {
            return nil
        }
        var start = closing.lowerBound - length - 1
        while start >= floor {
            let opening = start..<(start + length)
            if units[opening].allSatisfy({ $0 == delimiter }), isClear(opening), !isSpace(opening.upperBound),
                unit(at: opening.upperBound) != delimiter, !isWord(start - 1), unit(at: start - 1) != delimiter, !isWildcard(opening, opening: true),
                style != .code || !units[opening.upperBound..<closing.lowerBound].contains(delimiter),
                style == .code || !isInOpenCodeSpan(opening.lowerBound)
            {
                return InlineShortcut(
                    opening: opening, closing: closing, content: opening.upperBound..<closing.lowerBound,
                    format: length == 3 ? .boldItalic : .style(style))
            }
            start -= 1
        }
        return nil
    }

    /// Asterisks next to path separators and at the start of file patterns belong to the path.
    /// Use the same boundary for individual keys and whole lines inserted in one operation.
    static func isWildcard(after previous: UInt8?, before next: UInt8?, opening: Bool) -> Bool {
        func separator(_ byte: UInt8?) -> Bool {
            byte == UInt8(ascii: "/") || byte == UInt8(ascii: "\\")
        }
        return separator(previous) || separator(next) || (opening && next == UInt8(ascii: "."))
    }

    private func isWildcard(_ range: Range<Int>, opening: Bool) -> Bool {
        guard marks == .slack, units[range.lowerBound] == UInt16(UInt8(ascii: "*")) else { return false }
        return Self.isWildcard(
            after: unit(at: range.lowerBound - 1).flatMap(UInt8.init(exactly:)),
            before: unit(at: range.upperBound).flatMap(UInt8.init(exactly:)), opening: opening)
    }

    /// Whether `offset` follows an odd number of backticks on its line: a code span is open there, and what is typed
    /// inside it stays literal until its closing backtick, as Slack's composer keeps it.
    private func isInOpenCodeSpan(_ offset: Int) -> Bool {
        let tick = UInt16(UInt8(ascii: "`"))
        var count = 0
        for index in floor..<offset where units[index] == tick && isClear(index..<(index + 1)) {
            count += 1
        }
        return count % 2 == 1
    }

    /// An explicit web address and label in Slack's angle-bracket form. Use the same link
    /// representation as the toolbar, including its destination checks and Undo operation.
    private func labelledLink() -> InlineShortcut? {
        let end = caret - 1
        let pipe = UInt16(UInt8(ascii: "|"))
        guard let start = units[floor..<end].lastIndex(of: UInt16(UInt8(ascii: "<"))),
            let split = units[start..<end].firstIndex(of: pipe), split + 1 < end,
            !isSpace(start + 1), !isSpace(split - 1), !isSpace(split + 1), !isSpace(end - 1),
            !units[(split + 1)..<end].contains(where: { $0 == pipe || $0 == UInt16(UInt8(ascii: ">")) }),
            isClear(start..<(start + 1)), isClear(split..<caret), !isInOpenCodeSpan(start)
        else { return nil }
        let address = String(decoding: units[(start + 1)..<split], as: UTF16.self)
        guard let url = try? LinkURL(address), url.scheme == .https || url.scheme == .http,
            MentionTarget.fromLink(address) == nil else { return nil }
        return InlineShortcut(
            opening: start..<(split + 1), closing: end..<caret, content: (split + 1)..<end, format: .link(url))
    }

    /// `[text](url)` closed by the typed `)`, for a URL with an allowlisted scheme.
    private func link() -> InlineShortcut? {
        let closeParen = caret - 1
        guard !isWord(caret), isClear(closeParen..<caret) else {
            return nil
        }
        var cursor = closeParen - 1
        // The final parenthesis closes the Markdown link only after balanced URL
        // components such as /wiki/Example_(film) have closed.
        var depth = 0
        while cursor > floor, !isSpace(cursor) {
            if units[cursor] == UInt16(UInt8(ascii: ")")) { depth += 1 }
            if units[cursor] == UInt16(UInt8(ascii: "(")) {
                if depth == 0 { break }
                depth -= 1
            }
            cursor -= 1
        }
        let openParen = cursor
        guard openParen > floor, units[openParen] == UInt16(UInt8(ascii: "(")), units[openParen - 1] == UInt16(UInt8(ascii: "]")),
            openParen + 1 < closeParen,
            let url = try? LinkURL(String(decoding: units[(openParen + 1)..<closeParen], as: UTF16.self))
        else {
            return nil
        }
        let closeBracket = openParen - 1
        guard let openBracket = units[floor..<closeBracket].lastIndex(where: { $0 == UInt16(UInt8(ascii: "[")) || $0 == UInt16(UInt8(ascii: "]")) }),
            units[openBracket] == UInt16(UInt8(ascii: "[")), openBracket + 1 < closeBracket, isClear(openBracket..<(openBracket + 1)),
            isClear(closeBracket..<(openParen + 1))
        else {
            return nil
        }
        return InlineShortcut(
            opening: openBracket..<(openBracket + 1), closing: closeBracket..<caret,
            content: (openBracket + 1)..<closeBracket, format: .link(url))
    }

    /// The unit at `offset`, or `nil` outside the paragraph.
    private func unit(at offset: Int) -> UInt16? {
        offset >= 0 && offset < units.count ? units[offset] : nil
    }

    /// Whether `range` overlaps no opaque range.
    private func isClear(_ range: Range<Int>) -> Bool {
        !opaque.contains { $0.overlaps(range) }
    }

    /// Whether the unit at `offset` is whitespace; outside the paragraph it is not.
    private func isSpace(_ offset: Int) -> Bool {
        guard let unit = unit(at: offset) else {
            return false
        }
        return unit < 0x80 ? HTMLBytes.isWhitespace(UInt8(unit)) : Self.unicodeSpaces.contains(unit)
    }

    /// Whether the unit at `offset` belongs to a word (a letter or digit); outside the paragraph it does not.
    /// Surrogates count as word characters, which keeps a delimiter next to an emoji or a rare letter literal.
    private func isWord(_ offset: Int) -> Bool {
        guard let unit = unit(at: offset) else {
            return false
        }
        guard unit >= 0x80 else {
            return HTMLBytes.isASCIIAlphanumeric(UInt8(unit))
        }
        guard let scalar = Unicode.Scalar(unit) else {
            return true
        }
        return ScalarClass.isWord(scalar)
    }

    /// The non-ASCII whitespace of the BMP.
    private static let unicodeSpaces: Set<UInt16> = [
        0x85, 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ]
}

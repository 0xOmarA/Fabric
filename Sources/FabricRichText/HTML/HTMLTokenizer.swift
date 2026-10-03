/// A byte-level HTML tokenizer over UTF-8, linear in the input and free of regular expressions (ES 1.7.3).
///
/// It follows the WHATWG tokenizer closely enough for message HTML: quoted and unquoted attributes, comments
/// and bogus comments, raw-text elements whose content is dropped (`script`, `style`, `noscript` and the
/// other raw-text elements), `title` and `textarea` as escapable raw text, character references decoded
/// once, CR and CRLF normalised to LF and NUL dropped. A tag cut off by the end of the input is dropped, as
/// the standard says. Tag and attribute names are lower-cased ASCII.
///
/// ```swift
/// var tokenizer = HTMLTokenizer("<b class=x>a &amp; b</b>")
/// while let token = tokenizer.next() { ... }   // startTag(b), text("a & b"), endTag("b")
/// ```
struct HTMLTokenizer: IteratorProtocol, Sequence {
    /// The input.
    private let bytes: [UInt8]
    /// The next byte to read.
    private var index = 0
    /// A tag found after text, returned by the following call.
    private var pending: HTMLToken?
    /// How the bytes after the last start tag are read.
    private var mode = ContentMode.data

    /// A tokenizer over `html`.
    init(_ html: String) {
        bytes = Array(html.utf8)
    }

    /// The next token, or `nil` at the end of the input.
    mutating func next() -> HTMLToken? {
        if let token = pending {
            pending = nil
            return token
        }
        switch mode {
        case .data:
            return nextInData()
        case .rawText(let name):
            index = endTagPosition(of: name)
            mode = .data
            return nextInData()
        case .escapableRawText(let name):
            let end = endTagPosition(of: name)
            let text = decodedText(from: index, to: end)
            index = end
            mode = .data
            return text.isEmpty ? nextInData() : .text(String(decoding: text, as: UTF8.self))
        case .plaintext:
            guard index < bytes.count else {
                return nil
            }
            let text = String(decoding: bytes[index...], as: UTF8.self)
            index = bytes.count
            return .text(text)
        }
    }

    /// The next token in the data state: text up to the next tag, or the tag itself.
    private mutating func nextInData() -> HTMLToken? {
        var text: [UInt8] = []
        while index < bytes.count {
            let special = bytes[index...].firstIndex(where: Self.isSpecialInData) ?? bytes.count
            text.append(contentsOf: bytes[index..<special])
            index = special
            guard index < bytes.count else {
                break
            }
            switch bytes[index] {
            case UInt8(ascii: "<"):
                switch markup() {
                case .token(let token):
                    if text.isEmpty {
                        return token
                    }
                    pending = token
                    return .text(String(decoding: text, as: UTF8.self))
                case .skipped:
                    continue
                case .literal:
                    text.append(UInt8(ascii: "<"))
                    index += 1
                }
            case UInt8(ascii: "&"):
                index += CharacterReferences.decode(bytes, at: index, end: bytes.count, context: .text, into: &text)
            case 0x0D:
                text.append(0x0A)
                index += index + 1 < bytes.count && bytes[index + 1] == 0x0A ? 2 : 1
            default:
                index += 1
            }
        }
        return text.isEmpty ? nil : .text(String(decoding: text, as: UTF8.self))
    }

    /// Reads the markup at `index` (a `<`): a tag, a comment, a bogus comment, or a literal `<`.
    private mutating func markup() -> Markup {
        let next = index + 1
        guard next < bytes.count else {
            return .literal
        }
        let byte = bytes[next]
        if byte == UInt8(ascii: "!") {
            skipDeclaration()
            return .skipped
        }
        if byte == UInt8(ascii: "?") {
            skipPast(UInt8(ascii: ">"), from: next)
            return .skipped
        }
        if byte == UInt8(ascii: "/") {
            return endTag(at: next + 1)
        }
        guard HTMLBytes.isASCIIAlpha(byte) else {
            return .literal
        }
        index = next
        let name = readTagName()
        guard case .complete(let attributes) = readAttributes() else {
            index = bytes.count
            return .skipped
        }
        mode = ContentMode.after(startTag: name)
        return .token(.startTag(HTMLStartTag(name: name, attributes: attributes)))
    }

    /// Reads `</name ...>` whose name starts at `start`; `</>` is skipped and `</` followed by anything else is
    /// a bogus comment.
    private mutating func endTag(at start: Int) -> Markup {
        guard start < bytes.count else {
            return .literal
        }
        if bytes[start] == UInt8(ascii: ">") {
            index = start + 1
            return .skipped
        }
        guard HTMLBytes.isASCIIAlpha(bytes[start]) else {
            skipPast(UInt8(ascii: ">"), from: start)
            return .skipped
        }
        index = start
        let name = readTagName()
        guard case .complete = readAttributes() else {
            index = bytes.count
            return .skipped
        }
        return .token(.endTag(name))
    }

    /// Skips `<!-- ... -->` (with the abrupt `<!-->` and `<!--->` forms and the `--!>` close) or any other
    /// `<! ... >`.
    private mutating func skipDeclaration() {
        let commentOpen = Array("<!--".utf8)
        guard bytes[index...].starts(with: commentOpen) else {
            skipPast(UInt8(ascii: ">"), from: index + 2)
            return
        }
        let body = index + commentOpen.count
        if bytes[body...].starts(with: [UInt8(ascii: ">")]) {
            index = body + 1
            return
        }
        if bytes[body...].starts(with: Array("->".utf8)) {
            index = body + 2
            return
        }
        var cursor = body
        while cursor < bytes.count {
            if bytes[cursor...].starts(with: Array("-->".utf8)) {
                index = cursor + 3
                return
            }
            if bytes[cursor...].starts(with: Array("--!>".utf8)) {
                index = cursor + 4
                return
            }
            cursor += 1
        }
        index = bytes.count
    }

    /// Moves `index` past the next `terminator` at or after `start`, or to the end.
    private mutating func skipPast(_ terminator: UInt8, from start: Int) {
        index = bytes[Swift.min(start, bytes.count)...].firstIndex(of: terminator).map { $0 + 1 } ?? bytes.count
    }

    /// Reads a tag name at `index`, up to whitespace, `/` or `>`, lower-cased.
    private mutating func readTagName() -> String {
        let start = index
        while index < bytes.count, !Self.endsName(bytes[index]) {
            index += 1
        }
        return Self.lowercasedName(bytes[start..<index])
    }

    /// Reads the attributes after a tag name through the closing `>`; the first of duplicate names wins.
    private mutating func readAttributes() -> AttributeList {
        var attributes: [HTMLAttribute] = []
        while true {
            while index < bytes.count, HTMLBytes.isWhitespace(bytes[index]) || bytes[index] == UInt8(ascii: "/") {
                index += 1
            }
            guard index < bytes.count else {
                return .cutOff
            }
            if bytes[index] == UInt8(ascii: ">") {
                index += 1
                return .complete(attributes)
            }
            let nameStart = index
            index += 1
            while index < bytes.count, !Self.endsName(bytes[index]), bytes[index] != UInt8(ascii: "=") {
                index += 1
            }
            let name = Self.lowercasedName(bytes[nameStart..<index])
            guard case .value(let value) = readAttributeValue() else {
                return .cutOff
            }
            if !attributes.contains(where: { $0.name == name }) {
                attributes.append(HTMLAttribute(name: name, value: value))
            }
        }
    }

    /// Reads `= value` after an attribute name, quoted or not; no `=` means an empty value.
    private mutating func readAttributeValue() -> AttributeValue {
        var cursor = index
        while cursor < bytes.count, HTMLBytes.isWhitespace(bytes[cursor]) {
            cursor += 1
        }
        guard cursor < bytes.count, bytes[cursor] == UInt8(ascii: "=") else {
            index = cursor
            return .value("")
        }
        cursor += 1
        while cursor < bytes.count, HTMLBytes.isWhitespace(bytes[cursor]) {
            cursor += 1
        }
        guard cursor < bytes.count else {
            return .cutOff
        }
        let quote = bytes[cursor]
        if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
            guard let close = bytes[(cursor + 1)...].firstIndex(of: quote) else {
                return .cutOff
            }
            index = close + 1
            return .value(attributeText(from: cursor + 1, to: close))
        }
        let end =
            bytes[cursor...].firstIndex { HTMLBytes.isWhitespace($0) || $0 == UInt8(ascii: ">") } ?? bytes.count
        index = end
        return .value(attributeText(from: cursor, to: end))
    }

    /// The text of an attribute value with references decoded, CR normalised and NUL dropped.
    private func attributeText(from start: Int, to end: Int) -> String {
        String(decoding: decodedText(from: start, to: end, context: .attribute), as: UTF8.self)
    }

    /// The text between `start` and `end` with references decoded for `context`, CR normalised and NUL
    /// dropped, as attribute values and escapable raw text read it.
    private func decodedText(from start: Int, to end: Int, context: CharacterReferences.Context = .text) -> [UInt8] {
        var output: [UInt8] = []
        var cursor = start
        while cursor < end {
            switch bytes[cursor] {
            case UInt8(ascii: "&"):
                cursor += CharacterReferences.decode(bytes, at: cursor, end: end, context: context, into: &output)
            case 0x0D:
                output.append(0x0A)
                cursor += cursor + 1 < end && bytes[cursor + 1] == 0x0A ? 2 : 1
            case 0:
                cursor += 1
            default:
                output.append(bytes[cursor])
                cursor += 1
            }
        }
        return output
    }

    /// The position of the `</name` that ends raw text, or the end of the input.
    private func endTagPosition(of name: String) -> Int {
        let pattern = Array("</".utf8) + Array(name.utf8)
        var cursor = index
        while let candidate = bytes[cursor...].firstIndex(of: UInt8(ascii: "<")) {
            let after = candidate + pattern.count
            if HTMLBytes.hasCaseInsensitivePrefix(bytes[candidate...], pattern),
                after == bytes.count || Self.endsName(bytes[after])
            {
                return candidate
            }
            cursor = candidate + 1
        }
        return bytes.count
    }

    /// A tag or attribute name lower-cased; names are almost always lower case already, so the bytes are only
    /// copied when an upper-case letter is present.
    private static func lowercasedName(_ name: ArraySlice<UInt8>) -> String {
        guard name.contains(where: { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) }) else {
            return String(decoding: name, as: UTF8.self)
        }
        return String(decoding: name.map(HTMLBytes.asciiLowercased), as: UTF8.self)
    }

    /// Bytes that interrupt a text run in the data state.
    private static func isSpecialInData(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "<") || byte == UInt8(ascii: "&") || byte == 0x0D || byte == 0
    }

    /// Bytes that end a tag or attribute name.
    private static func endsName(_ byte: UInt8) -> Bool {
        HTMLBytes.isWhitespace(byte) || byte == UInt8(ascii: "/") || byte == UInt8(ascii: ">")
    }
}

/// How the bytes after a start tag are read.
private enum ContentMode {
    /// Ordinary content.
    case data
    /// Raw text whose content is dropped until the end tag of `name`.
    case rawText(String)
    /// Text with references until the end tag of `name`, without tags.
    case escapableRawText(String)
    /// Everything to the end is text.
    case plaintext

    /// The mode after a start tag of `name`.
    static func after(startTag name: String) -> ContentMode {
        switch name {
        case "script", "style", "xmp", "iframe", "noembed", "noframes", "noscript": .rawText(name)
        case "title", "textarea": .escapableRawText(name)
        case "plaintext": .plaintext
        default: .data
        }
    }
}

/// What the markup at a `<` turned out to be.
private enum Markup {
    /// A tag.
    case token(HTMLToken)
    /// A comment, a bogus comment, `</>` or a tag cut off by the end of the input.
    case skipped
    /// Not markup: the `<` is text.
    case literal
}

/// The attributes of a tag, or the end of the input inside the tag.
private enum AttributeList {
    /// The tag closed with `>`.
    case complete([HTMLAttribute])
    /// The input ended inside the tag.
    case cutOff
}

/// An attribute value, or the end of the input inside it.
private enum AttributeValue {
    /// The decoded value.
    case value(String)
    /// The input ended inside the value.
    case cutOff
}

internal import FabricCore

/// Slack's markup in text that reached the box whole (pasted, dropped, set by a program), applied when the message is
/// sent, as Slack applies it: `*bold*`, `_italic_`, `~strike~`, `` `code` ``, a known `:name:` as its emoji, lines
/// starting with `>` as a quote and ```` ``` ```` fences as a code block. Text the box formatted while it was typed has
/// no markers left, so it goes as it is; web addresses and code keep their characters.
///
/// ```swift
/// SlackMarkup.converted(RichDocument(blocks: [.paragraph([.text("*hi* :wave:")])]), emoji: { $0 == "wave" ? "👋" : nil })
/// // [.paragraph([.styled(.bold, [.text("hi")]), .text(" 👋")])]
/// ```
package enum SlackMarkup {
    /// The fence that opens and closes a code block.
    private static let fence = "```"
    /// The longest emoji name looked for.
    private static let longestName = 62

    /// One line of a run of paragraphs.
    private struct Line {
        var inlines: [RichInline]
        /// Whether a paragraph starts with it.
        var opensParagraph: Bool
    }

    /// `document` with Slack's markup in its text applied; `emoji` gives the emoji of a name, nil for an unknown one.
    /// Neighbouring paragraphs are read as one run of lines, so a fence or quote may span them.
    package static func converted(_ document: RichDocument, emoji: (String) -> String?) -> RichDocument {
        var out: [RichBlock] = []
        var run: [Line] = []
        for block in document.blocks {
            if case .paragraph(let inlines) = block {
                run += lines(of: inlines)
            } else {
                out += blocks(ofLines: run, emoji: emoji)
                run = []
                out.append(nested(block, emoji: emoji))
            }
        }
        return RichDocument(blocks: out + blocks(ofLines: run, emoji: emoji))
    }

    /// `block` inside a list or quote, or a heading: its text's inline markup applied.
    private static func nested(_ block: RichBlock, emoji: (String) -> String?) -> RichBlock {
        switch block {
        case .paragraph(let inlines): .paragraph(inline(inlines, emoji: emoji))
        case .heading(let level, let inlines): .heading(level, inline(inlines, emoji: emoji))
        case .quote(let blocks): .quote(blocks.map { nested($0, emoji: emoji) })
        case .list(let style, let items): .list(style, items: items.map { $0.map { nested($0, emoji: emoji) } })
        case .codeBlock, .table, .details, .rule, .maths: block
        }
    }

    /// The lines of a paragraph, split at its line breaks.
    private static func lines(of inlines: [RichInline]) -> [Line] {
        var lines = [Line(inlines: [], opensParagraph: true)]
        for inline in inlines {
            if case .lineBreak = inline {
                lines.append(Line(inlines: [], opensParagraph: false))
            } else {
                lines[lines.count - 1].inlines.append(inline)
            }
        }
        return lines
    }

    /// The blocks a run of paragraphs' `lines` make: fenced code blocks, runs of `>` lines as quotes, the rest as the
    /// paragraphs they were.
    private static func blocks(ofLines lines: [Line], emoji: (String) -> String?) -> [RichBlock] {
        let texts = lines.map { plainText(of: $0.inlines) }
        var blocks: [RichBlock] = []
        var plain: [Line] = []
        var quoted: [[RichInline]] = []
        func flushPlain() {
            for (index, line) in plain.enumerated() where index == 0 || line.opensParagraph {
                let rest = plain[(index + 1)...].prefix { !$0.opensParagraph }
                blocks.append(.paragraph(inline(joined([line.inlines] + rest.map(\.inlines)), emoji: emoji)))
            }
            plain = []
        }
        func flushQuote() {
            if !quoted.isEmpty { blocks.append(.quote([.paragraph(inline(joined(quoted), emoji: emoji))])) }
            quoted = []
        }
        var index = 0
        while index < lines.count {
            if let end = fenceEnd(openingAt: index, in: texts) {
                flushPlain()
                flushQuote()
                blocks.append(.codeBlock(.unspecified, UserText(code(texts[index...end]))))
                index = end + 1
                continue
            }
            if let rest = quotedRest(of: lines[index].inlines) {
                flushPlain()
                quoted.append(rest)
            } else {
                flushQuote()
                plain.append(lines[index])
            }
            index += 1
        }
        flushPlain()
        flushQuote()
        return blocks
    }

    /// The index of the line that closes a fence opened at `start`, the same line for ```` ```code``` ````; nil when
    /// the line opens none or no line closes it, as Slack leaves an unclosed fence as typed.
    private static func fenceEnd(openingAt start: Int, in texts: [String]) -> Int? {
        let opening = texts[start]
        guard opening.hasPrefix(fence) else {
            return nil
        }
        if opening.count >= 2 * fence.count + 1, opening.hasSuffix(fence) {
            return start
        }
        return texts.indices.dropFirst(start + 1).first { texts[$0].hasSuffix(fence) }
    }

    /// The code between a fence's markers, without the empty first and last lines a fence on its own line leaves.
    private static func code(_ lines: ArraySlice<String>) -> String {
        var inner = Array(lines)
        inner[0] = String(inner[0].dropFirst(fence.count))
        inner[inner.count - 1] = String(inner[inner.count - 1].dropLast(fence.count))
        if inner.count > 1, inner.first?.isEmpty == true { inner.removeFirst() }
        if inner.count > 1, inner.last?.isEmpty == true { inner.removeLast() }
        return inner.joined(separator: "\n")
    }

    /// The line after its `>` marker and one space, when it starts with one.
    private static func quotedRest(of line: [RichInline]) -> [RichInline]? {
        guard case .text(let first)? = line.first else {
            return nil
        }
        let text = first.revealForDisplay()
        guard text.hasPrefix(">") else {
            return nil
        }
        var rest = text.dropFirst()
        if rest.first == " " { rest = rest.dropFirst() }
        return (rest.isEmpty ? [] : [.text(UserText(String(rest)))]) + line.dropFirst()
    }

    /// `lines` joined by line breaks.
    private static func joined(_ lines: [[RichInline]]) -> [RichInline] {
        Array(lines.map { $0 }.joined(separator: [.lineBreak]))
    }

    /// The characters of `inlines` as shown.
    private static func plainText(of inlines: [RichInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let text): text.revealForDisplay()
            case .styled(_, let children), .link(_, let children), .mention(_, let children, _), .colored(_, let children),
                .spoiler(_, let children), .maths(_, let children):
                plainText(of: children)
            case .inlineImage(_, let alt, _): alt.revealForDisplay()
            case .lineBreak: "\n"
            }
        }.joined()
    }

    /// `inlines` with the markup of their text applied; code, links, mentions and pictures stay as they are.
    private static func inline(_ inlines: [RichInline], emoji: (String) -> String?) -> [RichInline] {
        merged(inlines.flatMap { inline -> [RichInline] in
            switch inline {
            case .text(let text): return converted(text.revealForDisplay(), emoji: emoji)
            case .styled(.code, _): return [inline]
            case .styled(let style, let children): return [.styled(style, self.inline(children, emoji: emoji))]
            case .colored(let colors, let children): return [.colored(colors, self.inline(children, emoji: emoji))]
            case .spoiler(let reason, let children): return [.spoiler(reason, self.inline(children, emoji: emoji))]
            case .link, .mention, .inlineImage, .maths, .lineBreak: return [inline]
            }
        })
    }

    /// The inlines of `text`, web addresses in it kept as typed and the rest's markup applied.
    private static func converted(_ text: String, emoji: (String) -> String?) -> [RichInline] {
        var out: [RichInline] = []
        var start = text.startIndex
        for match in LinkScanner.matches(in: text) where match.range.lowerBound >= start {
            out += marked(Array(text[start..<match.range.lowerBound]), emoji: emoji)
            out.append(.text(UserText(String(text[match.range]))))
            start = match.range.upperBound
        }
        out += marked(Array(text[start...]), emoji: emoji)
        return merged(out)
    }

    /// The inlines of `characters` with their marks and emoji names applied.
    private static func marked(_ characters: [Character], emoji: (String) -> String?) -> [RichInline] {
        var out: [RichInline] = []
        var pending = ""
        func flush() {
            if !pending.isEmpty { out.append(.text(UserText(pending))) }
            pending = ""
        }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if let style = style(of: character), opens(characters, at: index), let close = close(characters, of: character, after: index) {
                flush()
                let inner = Array(characters[(index + 1)..<close])
                out.append(.styled(style, style == .code ? [.text(UserText(String(inner)))] : marked(inner, emoji: emoji)))
                index = close + 1
                continue
            }
            if character == ":", index == 0 || !isWordCharacter(characters[index - 1]),
                let (end, glyph) = shortcode(in: characters, after: index, emoji: emoji)
            {
                pending += glyph
                index = end + 1
                continue
            }
            pending.append(character)
            index += 1
        }
        flush()
        return merged(out)
    }

    /// The style a delimiter gives.
    private static func style(of character: Character) -> InlineStyle? {
        switch character {
        case "*": .bold
        case "_": .italic
        case "~": .strikethrough
        case "`": .code
        default: nil
        }
    }

    /// Whether the delimiter at `index` may open: at the start or after a character that is no letter or digit, and
    /// before one that is no space and not the same delimiter.
    private static func opens(_ characters: [Character], at index: Int) -> Bool {
        guard index + 1 < characters.count else {
            return false
        }
        let next = characters[index + 1]
        let afterWord = index > 0 && isWordCharacter(characters[index - 1])
        return !afterWord && !next.isWhitespace && next != characters[index] && !isWildcard(characters, at: index, opening: true)
    }

    private static func isWildcard(_ text: [Character], at index: Int, opening: Bool) -> Bool {
        text[index] == "*" && InlineShortcutRules.isWildcard(
            after: index == 0 ? nil : text[index - 1].asciiValue,
            before: index + 1 == text.count ? nil : text[index + 1].asciiValue, opening: opening)
    }

    /// The index of the delimiter that closes the one at `index`: after no space, before no letter or digit, on the
    /// same line.
    private static func close(_ characters: [Character], of delimiter: Character, after index: Int) -> Int? {
        var candidate = index + 2
        while candidate < characters.count {
            let character = characters[candidate]
            if character.isNewline {
                return nil
            }
            if character == delimiter, !characters[candidate - 1].isWhitespace, !isWildcard(characters, at: candidate, opening: false),
                candidate + 1 == characters.count || !isWordCharacter(characters[candidate + 1])
            {
                return candidate
            }
            candidate += 1
        }
        return nil
    }

    /// The closing colon's index and the emoji of a known `:name:` whose opening colon is at `index`.
    private static func shortcode(in characters: [Character], after index: Int, emoji: (String) -> String?) -> (Int, String)? {
        var end = index + 1
        while end < characters.count, end - index <= longestName + 1, characters[end] != ":" {
            let character = characters[end]
            guard character.isASCII, character.isLetter || character.isNumber || "_+-".contains(character) else {
                return nil
            }
            end += 1
        }
        guard end < characters.count, end > index + 1, let glyph = emoji(String(characters[(index + 1)..<end])) else {
            return nil
        }
        return (end, glyph)
    }

    /// Whether `character` is a letter or digit, which a delimiter beside it is part of the word.
    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// `inlines` with neighbouring text runs joined.
    private static func merged(_ inlines: [RichInline]) -> [RichInline] {
        var out: [RichInline] = []
        for inline in inlines {
            if case .text(let next) = inline, case .text(let previous)? = out.last {
                out[out.count - 1] = .text(UserText(previous.revealForDisplay() + next.revealForDisplay()))
            } else {
                out.append(inline)
            }
        }
        return out
    }
}

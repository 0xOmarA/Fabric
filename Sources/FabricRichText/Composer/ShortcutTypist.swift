internal import FabricCore

/// Types text into a model of the composer, character by character, applying the same shortcuts the
/// composer applies, and builds the resulting document.
///
/// This is the conversion behind "Paste as Formatted Markdown" and the oracle of the composer tests: each
/// line starts as a plain paragraph, a block shortcut turns it into a list item, quote, heading or code fence,
/// and inline shortcuts style text as their closing delimiters arrive. Where a paste knows the next character
/// it is passed as lookahead, so a delimiter followed by a letter stays literal ("never inside a word").
/// Consecutive plain lines form one paragraph joined by line breaks, so the document's visible text is the
/// typed text without the markers the shortcuts consumed.
struct ShortcutTypist {
    /// The settings shortcuts follow.
    let settings: ShortcutSettings
    private let pasting: Bool
    /// Finished lines and code blocks.
    private var entries: [TypedEntry] = []
    /// The line being typed.
    private var line = TypedLine()
    /// Whether the current line starts a composer paragraph. A paste can begin within an existing line.
    private var startsParagraph: Bool
    /// Whether typing is inside a code fence.
    private var mode = TypingMode.lines
    /// The work the inline shortcut rules did so far.
    private(set) var work = TypingWork()

    /// The longest block marker with its space (`999999999. `); only lines this short are checked for one.
    private static let longestBlockMarker = 11

    /// A typist with `settings`.
    init(settings: ShortcutSettings, startsParagraph: Bool, pasting: Bool = false) {
        self.pasting = pasting
        self.settings = settings
        self.startsParagraph = startsParagraph
    }

    /// Types `text`.
    mutating func type(_ text: String) {
        var characters = text.makeIterator()
        var next = characters.next()
        while let character = next {
            next = characters.next()
            type(character, lookahead: next)
        }
    }

    /// The document typed so far.
    func document() -> RichDocument {
        var all = entries
        switch mode {
        case .lines:
            all.append(.line(line))
        case .code(let language, let lines, let current):
            // A closing fence at end of input has no newline to call newline().
            let body = current == "```" ? lines : lines + [current]
            all.append(.code(language, body.joined(separator: "\n")))
        }
        return RichDocument(blocks: Self.blocks(of: all))
    }

    /// Types one character.
    private mutating func type(_ character: Character, lookahead: Character?) {
        if character == "\n" || character == "\r\n" || character == "\r" {
            newline()
            return
        }
        switch mode {
        case .code(let language, let lines, let current):
            mode = .code(language, lines: lines, current: current + String(character))
        case .lines:
            line.append(character)
            if pasting, startsParagraph, case .plain = line.kind {
                // A bare marker between quoted lines is one empty quoted line.
                if character == ">", lookahead?.isNewline != false, line.units.count == 1 {
                    line.convert(BlockShortcut(marker: 0..<1, block: .quote))
                } else if character == " ", line.units.count <= 64, case .line(let previous) = entries.last,
                          previous.kind.isList {
                    line.convertIndentedItem(settings: settings)
                }
            }
            if startsParagraph, character == " ", case .plain = line.kind, line.units.count <= Self.longestBlockMarker,
                case .convert(let shortcut) = MarkdownShortcuts.blockShortcut(in: line.text, typed: " ", settings: settings)
            {
                line.convert(shortcut)
            }
            guard "*_~`)".contains(character) else {
                return
            }
            let window = line.window(lookahead: lookahead)
            work.record(units: window.text.utf16.count)
            let result = MarkdownShortcuts.inlineShortcut(
                in: window.text, caret: window.caret, opaque: window.opaque, settings: settings, marks: .markdown)
            if case .format(let shortcut) = result {
                line.apply(shortcut.shifted(by: window.offset))
            }
        }
    }

    /// Ends the current line, opening or closing a code fence where the line asks for it.
    private mutating func newline() {
        switch mode {
        case .code(let language, let lines, let current):
            if current == "```" {
                entries.append(.code(language, lines.joined(separator: "\n")))
                mode = .lines
            } else {
                mode = .code(language, lines: lines + [current], current: "")
            }
        case .lines:
            if startsParagraph, case .plain = line.kind,
                case .convert(let shortcut) = MarkdownShortcuts.blockShortcut(in: line.text, typed: "\n", settings: settings),
                case .codeBlock(let language) = shortcut.block
            {
                mode = .code(language, lines: [], current: "")
            } else {
                entries.append(.line(line))
            }
            line = TypedLine()
            startsParagraph = true
        }
    }

    /// Groups typed entries into blocks.
    private static func blocks(of entries: [TypedEntry]) -> [RichBlock] {
        var blocks: [RichBlock] = []
        var group: [TypedLine] = []
        let flush = { (group: inout [TypedLine], blocks: inout [RichBlock]) in
            if let block = block(of: group) {
                blocks.append(block)
            }
            group.removeAll()
        }
        for entry in entries {
            switch entry {
            case .code(let language, let text):
                flush(&group, &blocks)
                blocks.append(.codeBlock(language, UserText(text)))
            case .line(let typed):
                if let first = group.first, !(first.kind.isList && typed.indent > 0), !first.kind.continuesGroup(with: typed.kind) {
                    flush(&group, &blocks)
                }
                group.append(typed)
            }
        }
        flush(&group, &blocks)
        if blocks.first == .paragraph([]) { blocks.removeFirst() }
        if blocks.last == .paragraph([]) { blocks.removeLast() }
        return blocks
    }

    /// The block of a group of lines of one kind, including an empty paragraph for a blank between structural blocks.
    private static func block(of group: [TypedLine]) -> RichBlock? {
        guard let first = group.first else {
            return nil
        }
        if first.kind.isList {
            var index = 0
            return list(group, index: &index, depth: 0)
        }
        let joined = group.enumerated().flatMap { index, typed in
            (index == 0 ? [] : [RichInline.lineBreak]) + typed.inlines()
        }
        switch first.kind {
        case .plain:
            return .paragraph(joined)
        case .bulletedItem, .numberedItem: return nil
        case .quote:
            return .quote(joined.isEmpty ? [] : [.paragraph(joined)])
        case .heading(let level):
            return .heading(level, joined)
        }
    }

    /// Indentation relative to the parent determines nesting, regardless of whether
    /// the source uses tabs, two spaces or four. Bound recursion to the editor's five levels.
    private static func list(_ lines: [TypedLine], index: inout Int, depth: Int) -> RichBlock {
        let first = lines[index]
        var items: [[RichBlock]] = []
        while index < lines.count, lines[index].indent >= first.indent,
              first.kind.continuesGroup(with: lines[index].kind) {
            var blocks = item(lines[index])
            index += 1
            while index < lines.count, lines[index].indent > first.indent {
                if depth < 4 {
                    blocks.append(list(lines, index: &index, depth: depth + 1))
                } else {
                    items.append(blocks)
                    blocks = item(lines[index])
                    index += 1
                }
            }
            items.append(blocks)
        }
        if case .numberedItem(let start) = first.kind { return .list(.numbered(start: start), items: items) }
        return .list(.bulleted, items: items)
    }

    /// One list item of a line.
    private static func item(_ typed: TypedLine) -> [RichBlock] {
        let inlines = typed.inlines()
        return inlines.isEmpty ? [] : [.paragraph(inlines)]
    }
}

/// The work typing did: how much text the inline shortcut rules were handed (C98, ES-B5). Each keystroke that can
/// close a shortcut hands the rules the end of its line, at most a window plus the delimiter and the lookahead, so
/// typing costs the same per keystroke however long the line grows.
package struct TypingWork: Sendable, Equatable {
    /// The keystrokes that ran the inline shortcut rules.
    package private(set) var ruleRuns = 0
    /// The UTF-16 units the rules were handed over all those keystrokes.
    package private(set) var unitsHanded = 0
    /// The most UTF-16 units the rules were handed for one keystroke.
    package private(set) var largestKeystroke = 0

    /// No work yet.
    package init() {}

    /// Adds the work of another typing.
    mutating func add(_ other: TypingWork) {
        ruleRuns &+= other.ruleRuns
        unitsHanded &+= other.unitsHanded
        largestKeystroke = max(largestKeystroke, other.largestKeystroke)
    }

    /// Counts one run of the rules over `units` UTF-16 units.
    mutating func record(units: Int) {
        ruleRuns &+= 1
        unitsHanded &+= units
        largestKeystroke = max(largestKeystroke, units)
    }
}

/// A finished piece of typed text.
private enum TypedEntry {
    /// A line.
    case line(TypedLine)
    /// A fenced code block with its text.
    case code(CodeLanguage, String)
}

/// Whether typing is inside a code fence.
private enum TypingMode {
    /// Ordinary lines.
    case lines
    /// Inside a fence: the language, finished lines and the line being typed.
    case code(CodeLanguage, lines: [String], current: String)
}

/// The kind of block a typed line belongs to.
private enum LineKind {
    /// A plain paragraph line.
    case plain
    /// A bulleted item.
    case bulletedItem
    /// A numbered item; the list starts at the number.
    case numberedItem(ListStart)
    /// A quote line.
    case quote
    /// A heading.
    case heading(HeadingLevel)

    var isList: Bool {
        switch self {
        case .bulletedItem, .numberedItem: true
        default: false
        }
    }

    /// Whether a line of `next` kind joins a group that started with this kind.
    func continuesGroup(with next: LineKind) -> Bool {
        switch (self, next) {
        case (.plain, .plain), (.bulletedItem, .bulletedItem), (.numberedItem, .numberedItem), (.quote, .quote): true
        case (.plain, _), (.bulletedItem, _), (.numberedItem, _), (.quote, _), (.heading, _): false
        }
    }
}

/// The part of a line handed to the inline shortcut rules.
private struct ShortcutWindow {
    /// The text from the window's start, plus the lookahead character.
    let text: String
    /// The caret within `text`.
    let caret: Int
    /// The opaque ranges within `text`.
    let opaque: [Range<Int>]
    /// Where the window starts in the line.
    let offset: Int
}

/// Moving a shortcut found in a window back to line offsets.
extension InlineShortcut {
    /// The shortcut with every range moved by `offset`.
    fileprivate func shifted(by offset: Int) -> InlineShortcut {
        let move = { (range: Range<Int>) in (range.lowerBound + offset)..<(range.upperBound + offset) }
        return InlineShortcut(opening: move(opening), closing: move(closing), content: move(content), format: format)
    }
}

/// The formatting of one UTF-16 unit of a typed line.
private struct UnitFormat: Hashable {
    /// Styles applied by shortcuts.
    var styles: Set<InlineStyle> = []
    /// The link applied by `[text](url)`, if any.
    var link: LinkURL?

    /// Whether shortcuts treat the unit as opaque: inside a code span or a link.
    var isOpaque: Bool {
        styles.contains(.code) || link != nil
    }
}

/// A line being typed: its UTF-16 units and their formatting.
private struct TypedLine {
    /// The block kind.
    var kind = LineKind.plain
    private(set) var indent = 0

    mutating func convertIndentedItem(settings: ShortcutSettings) {
        let prefix = units.prefix { $0 == 32 || $0 == 9 }
        guard !prefix.isEmpty, units.count - prefix.count <= 11 else { return }
        let marker = String(decoding: units.dropFirst(prefix.count), as: UTF16.self)
        guard case .convert(let shortcut) = MarkdownShortcuts.blockShortcut(in: marker, typed: " ", settings: settings) else { return }
        switch shortcut.block {
        case .bulletedItem, .numberedItem:
            indent = prefix.reduce(0) { $0 + ($1 == 9 ? 4 : 1) }
            convert(BlockShortcut(marker: 0..<units.count, block: shortcut.block))
        default: break
        }
    }

    /// The units of the visible text.
    private(set) var units: [UInt16] = []
    /// The formatting of each unit.
    private var formats: [UnitFormat] = []

    /// The visible text.
    var text: String {
        String(decoding: units, as: UTF16.self)
    }

    /// Appends a typed character, unformatted.
    mutating func append(_ character: Character) {
        let added = Array(String(character).utf16)
        units.append(contentsOf: added)
        formats.append(contentsOf: repeatElement(UnitFormat(), count: added.count))
    }

    /// Removes a block marker and changes the line's kind.
    mutating func convert(_ shortcut: BlockShortcut) {
        remove(shortcut.marker)
        kind =
            switch shortcut.block {
            case .bulletedItem: .bulletedItem
            case .numberedItem(let start): .numberedItem(start)
            case .quote: .quote
            case .heading(let level): .heading(level)
            case .codeBlock, .divider: .plain
            }
    }

    /// Removes the delimiters of an inline shortcut and formats its content.
    mutating func apply(_ shortcut: InlineShortcut) {
        remove(shortcut.closing)
        remove(shortcut.opening)
        let shift = shortcut.opening.count
        let content = (shortcut.content.lowerBound - shift)..<(shortcut.content.upperBound - shift)
        guard content.lowerBound >= 0, content.upperBound <= formats.count else {
            return
        }
        formats[content] = ArraySlice(formats[content].map { format in
            var formatted = format
            switch shortcut.format {
            case .style(let style): formatted.styles.insert(style)
            case .boldItalic: formatted.styles.formUnion([.bold, .italic])
            case .link(let url): formatted.link = url
            }
            return formatted
        })
    }

    /// The end of the line that an inline shortcut at its end can reach, with `lookahead` after the caret,
    /// so typing a long line costs a bounded amount per character.
    func window(lookahead: Character?) -> ShortcutWindow {
        var start = max(0, units.count - InlineShortcutRules.window - 2)
        if start > 0, UTF16.isTrailSurrogate(units[start]) {
            start -= 1
        }
        let opaque = formats.indices[start...].reduce(into: [Range<Int>]()) { ranges, index in
            guard formats[index].isOpaque else {
                return
            }
            let local = index - start
            if let last = ranges.last, last.upperBound == local {
                ranges[ranges.count - 1] = last.lowerBound..<(local + 1)
            } else {
                ranges.append(local..<(local + 1))
            }
        }
        let text = String(decoding: units[start...], as: UTF16.self) + (lookahead.map { String($0) } ?? "")
        return ShortcutWindow(text: text, caret: units.count - start, opaque: opaque, offset: start)
    }

    /// The line as inlines: runs of equal formatting, styles nested in a fixed order inside the link.
    func inlines() -> [RichInline] {
        var runs: [RichInline] = []
        var start = 0
        while start < units.count {
            let format = formats[start]
            let end = formats[start...].firstIndex { $0 != format } ?? units.count
            runs.append(Self.inline(String(decoding: units[start..<end], as: UTF16.self), format: format))
            start = end
        }
        return runs
    }

    /// Removes the units in `range`.
    private mutating func remove(_ range: Range<Int>) {
        let clamped = range.clamped(to: 0..<units.count)
        units.removeSubrange(clamped)
        formats.removeSubrange(clamped)
    }

    /// Text with its formatting applied.
    private static func inline(_ text: String, format: UnitFormat) -> RichInline {
        let order: [InlineStyle] = [.code, .strikethrough, .italic, .underline, .superscript, .subscript, .bold]
        let styled = order.filter(format.styles.contains).reduce(RichInline.text(text)) { inner, style in
            .styled(style, [inner])
        }
        guard let url = format.link else {
            return styled
        }
        return .link(url, [styled])
    }
}

package import AppKit
internal import FabricCore
package import FabricRichText

/// Conversion between the composer's text storage and a `RichDocument` (ES 1.7.6), on the main actor in time
/// proportional to the text, which is capped at 64 KiB.
///
/// The text storage is the single source of truth while the user types (DESKTOP-06); the document exists only at
/// the edges: when a message is sent, when a draft is saved, and when a draft, an edit or a failed send is put back.
/// Each line of the text is a paragraph whose block is its `composerBlock` attribute; consecutive lines of the same
/// kind form one block exactly as `MarkdownShortcuts.document(typing:)` groups typed lines (plain lines join into one
/// paragraph with line breaks, list lines into one list, quote lines into one quote), so typing a text into the
/// composer and typing it into the shortcut typist give equal documents. Writing a document back and reading it
/// again gives the same document for every document the composer itself produces; content the composer cannot
/// edit (tables, details, colours, spoilers, pictures, maths) is written as its visible text; a custom emote is an emote
/// attachment (`EmoteAttachment`), so an edited message keeps its emotes.
///
/// ```swift
/// let document = ComposerSerializer.document(from: textView.textStorage)
/// textView.textStorage.setAttributedString(ComposerSerializer.attributedString(from: draft, typography: .standard))
/// ```
package enum ComposerSerializer {
    /// The document the composer's text shows. Empty lines at the start and the end are not part of it.
    package static func document(from text: NSAttributedString) -> RichDocument {
        RichDocument(blocks: ComposerLineGrouping.blocks(of: ComposerLineReader.lines(of: text)))
    }

    /// The composer text of `document`, drawn with `typography`.
    package static func attributedString(from document: RichDocument, typography: ComposerTypography) -> NSAttributedString {
        ComposerDocumentWriter(typography: typography).write(document)
    }
}

/// The kind of block one composer line belongs to.
nonisolated enum ComposerLineKind: Equatable {
    /// A plain paragraph line.
    case plain
    /// A bulleted list item.
    case bulletedItem
    /// A numbered list item; a list starts at the number of its first item.
    case numberedItem(ListStart)
    /// A quote line.
    case quote
    /// A heading.
    case heading(HeadingLevel)
    /// A line of a code block in a language.
    case code(CodeLanguage)
    /// A divider.
    case rule

    /// The kind of a paragraph with `block` (`nil` for a plain paragraph).
    init(_ block: ComposerBlock?) {
        switch block {
        case .none: self = .plain
        case .bulletedItem: self = .bulletedItem
        case .numberedItem(let start): self = .numberedItem(start)
        case .quote: self = .quote
        case .heading(let level): self = .heading(level)
        case .codeBlock(let language): self = .code(language)
        case .divider: self = .rule
        }
    }

    /// The paragraph block of this kind (`nil` for plain).
    var block: ComposerBlock? {
        switch self {
        case .plain: nil
        case .bulletedItem: .bulletedItem
        case .numberedItem(let start): .numberedItem(start)
        case .quote: .quote
        case .heading(let level): .heading(level)
        case .code(let language): .codeBlock(language)
        case .rule: .divider
        }
    }

    /// Whether a line of `next` kind joins a block that started with a line of this kind, as the shortcut typist
    /// groups lines; headings never join.
    func continuesGroup(with next: ComposerLineKind) -> Bool {
        switch (self, next) {
        case (.plain, .plain), (.bulletedItem, .bulletedItem), (.numberedItem, .numberedItem), (.quote, .quote): true
        case (.code(let language), .code(let other)): language == other
        case (.plain, _), (.bulletedItem, _), (.numberedItem, _), (.quote, _), (.heading, _), (.code, _), (.rule, _): false
        }
    }
}

/// One line of composer text, read.
nonisolated struct ComposerLine: Equatable {
    /// Its block kind.
    let kind: ComposerLineKind
    /// Its inline content (code lines hold one text run).
    let inlines: [RichInline]
    /// Its visible text, as code blocks keep it.
    let text: String
    /// A list item's nesting depth (0 for a top-level item and for every other line).
    let depth: Int
    /// Whether a list item or code line sits inside a quote.
    let quoted: Bool

    /// A line of its parts.
    init(kind: ComposerLineKind, inlines: [RichInline], text: String, depth: Int = 0, quoted: Bool = false) {
        self.kind = kind
        self.inlines = inlines
        self.text = text
        self.depth = depth
        self.quoted = quoted
    }

    /// Whether the line is part of a quote: a quote line, or a list item or code line inside one.
    var isInQuote: Bool {
        kind == .quote || quoted
    }

    /// Whether the line is a list item.
    var isListItem: Bool {
        switch kind {
        case .bulletedItem, .numberedItem: true
        case .plain, .quote, .heading, .code, .rule: false
        }
    }

    /// Whether the line shows nothing.
    var isEmpty: Bool {
        text.isEmpty
    }
}

/// Grouping of lines into blocks, the composer's half of the shortcut typist's rule.
nonisolated enum ComposerLineGrouping {
    /// The blocks of `lines`, without the empty plain lines at either end. A run of list lines becomes one or more
    /// lists, nested by the lines' depths (`lists(of:)`); a run of quote lines, with the list items and code inside it,
    /// becomes one quote (`quote(of:)`).
    static func blocks(of lines: [ComposerLine], trimmingEnds: Bool = true) -> [RichBlock] {
        let isBlank = { (line: ComposerLine) in line.kind == .plain && line.isEmpty }
        let start = trimmingEnds ? (lines.firstIndex { !isBlank($0) } ?? lines.endIndex) : lines.startIndex
        let end = trimmingEnds ? (lines.lastIndex { !isBlank($0) }.map { $0 + 1 } ?? start) : lines.endIndex
        var blocks: [RichBlock] = []
        var group: [ComposerLine] = []
        var listRun: [ComposerLine] = []
        var quoted: [ComposerLine] = []
        for line in lines[start..<max(start, end)] {
            if line.isInQuote {
                block(of: group).map { blocks.append($0) }
                group.removeAll()
                blocks += lists(of: listRun)
                listRun.removeAll()
                quoted.append(line)
                continue
            }
            if !quoted.isEmpty {
                blocks.append(quote(of: quoted))
                quoted.removeAll()
            }
            if line.isListItem {
                block(of: group).map { blocks.append($0) }
                group.removeAll()
                listRun.append(line)
                continue
            }
            if !listRun.isEmpty {
                blocks += lists(of: listRun)
                listRun.removeAll()
            }
            if line.kind == .rule {
                // Text typed onto a divider's line follows the divider.
                block(of: group).map { blocks.append($0) }
                group.removeAll()
                blocks.append(.rule)
                if !line.inlines.isEmpty {
                    group.append(ComposerLine(kind: .plain, inlines: line.inlines, text: line.text))
                }
                continue
            }
            if let first = group.first, !first.kind.continuesGroup(with: line.kind) {
                block(of: group).map { blocks.append($0) }
                group.removeAll()
            }
            group.append(line)
        }
        block(of: group).map { blocks.append($0) }
        blocks += lists(of: listRun)
        if !quoted.isEmpty {
            blocks.append(quote(of: quoted))
        }
        return blocks
    }

    /// The quote of a run of lines inside one: its own lines at the top level become the quote's paragraphs, its deeper
    /// lines a quote inside it, and its list items and code the lists and code blocks inside it.
    private static func quote(of lines: [ComposerLine]) -> RichBlock {
        let inner = lines.map { line -> ComposerLine in
            guard line.kind == .quote else {
                return ComposerLine(kind: line.kind, inlines: line.inlines, text: line.text, depth: line.depth)
            }
            return line.depth == 0
                ? ComposerLine(kind: .plain, inlines: line.inlines, text: line.text)
                : ComposerLine(kind: .quote, inlines: line.inlines, text: line.text, depth: line.depth - 1)
        }
        return .quote(blocks(of: inner, trimmingEnds: false).filter { $0 != .paragraph([]) })
    }

    /// The lists of a run of list lines. Each line's depth is first held to at most one more than the line before it
    /// (the first line's to 0), since a list nests only inside an item; then each depth's lines form the lists of that
    /// level, the deeper lines after an item nest inside it, and a change of kind (bulleted to numbered) at one level
    /// starts a new list there, as the shortcut typist groups lines.
    static func lists(of run: [ComposerLine]) -> [RichBlock] {
        var depths: [Int] = []
        for line in run {
            depths.append(min(line.depth, (depths.last ?? -1) + 1))
        }
        var position = 0
        return lists(of: run, depths: depths, at: 0, from: &position)
    }

    /// The lists at `depth` starting at `position`, which moves past every line they hold.
    private static func lists(of run: [ComposerLine], depths: [Int], at depth: Int, from position: inout Int) -> [RichBlock] {
        var lists: [RichBlock] = []
        var kind: ComposerLineKind?
        var items: [[RichBlock]] = []
        while position < run.count, depths[position] >= depth {
            let line = run[position]
            if let current = kind, !current.continuesGroup(with: line.kind) {
                list(kind: current, items: items).map { lists.append($0) }
                items.removeAll()
            }
            if kind == nil || items.isEmpty {
                kind = line.kind
            }
            position += 1
            var item = self.item(line)
            if position < run.count, depths[position] > depth {
                item += self.lists(of: run, depths: depths, at: depth + 1, from: &position)
            }
            items.append(item)
        }
        if let kind {
            list(kind: kind, items: items).map { lists.append($0) }
        }
        return lists
    }

    /// A list of `kind` holding `items`.
    private static func list(kind: ComposerLineKind, items: [[RichBlock]]) -> RichBlock? {
        switch kind {
        case .bulletedItem: .list(.bulleted, items: items)
        case .numberedItem(let start): .list(.numbered(start: start), items: items)
        case .plain, .quote, .heading, .code, .rule: nil
        }
    }

    /// The block of a group of lines of one kind; empty plain lines between blocks retain their place.
    private static func block(of group: [ComposerLine]) -> RichBlock? {
        guard let first = group.first else {
            return nil
        }
        let joined = group.enumerated().flatMap { index, line in (index == 0 ? [] : [RichInline.lineBreak]) + line.inlines }
        switch first.kind {
        case .plain: return .paragraph(joined)
        case .bulletedItem, .numberedItem: return lists(of: group).first
        case .quote: return quote(of: group)
        case .heading(let level): return .heading(level, joined)
        case .code(let language): return .codeBlock(language, UserText(group.map(\.text).joined(separator: "\n")))
        case .rule: return .rule
        }
    }

    /// One list item of a line.
    private static func item(_ line: ComposerLine) -> [RichBlock] {
        line.inlines.isEmpty ? [] : [.paragraph(line.inlines)]
    }
}

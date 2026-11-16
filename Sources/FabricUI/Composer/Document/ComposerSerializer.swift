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

    /// The kind of a paragraph with `block` (`nil` for a plain paragraph).
    init(_ block: ComposerBlock?) {
        switch block {
        case .none: self = .plain
        case .bulletedItem: self = .bulletedItem
        case .numberedItem(let start): self = .numberedItem(start)
        case .quote: self = .quote
        case .heading(let level): self = .heading(level)
        case .codeBlock(let language): self = .code(language)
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
        }
    }

    /// Whether a line of `next` kind joins a block that started with a line of this kind, as the shortcut typist
    /// groups lines; headings never join.
    func continuesGroup(with next: ComposerLineKind) -> Bool {
        switch (self, next) {
        case (.plain, .plain), (.bulletedItem, .bulletedItem), (.numberedItem, .numberedItem), (.quote, .quote): true
        case (.code(let language), .code(let other)): language == other
        case (.plain, _), (.bulletedItem, _), (.numberedItem, _), (.quote, _), (.heading, _), (.code, _): false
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

    /// Whether the line shows nothing.
    var isEmpty: Bool {
        text.isEmpty
    }
}

/// Grouping of lines into blocks, the composer's half of the shortcut typist's rule.
nonisolated enum ComposerLineGrouping {
    /// The blocks of `lines`, without the empty plain lines at either end.
    static func blocks(of lines: [ComposerLine]) -> [RichBlock] {
        let isBlank = { (line: ComposerLine) in line.kind == .plain && line.isEmpty }
        let start = lines.firstIndex { !isBlank($0) } ?? lines.endIndex
        let end = lines.lastIndex { !isBlank($0) }.map { $0 + 1 } ?? start
        var blocks: [RichBlock] = []
        var group: [ComposerLine] = []
        for line in lines[start..<max(start, end)] {
            if let first = group.first, !first.kind.continuesGroup(with: line.kind) {
                block(of: group).map { blocks.append($0) }
                group.removeAll()
            }
            group.append(line)
        }
        block(of: group).map { blocks.append($0) }
        return blocks
    }

    /// The block of a group of lines of one kind; a group of empty plain lines is no block.
    private static func block(of group: [ComposerLine]) -> RichBlock? {
        guard let first = group.first else {
            return nil
        }
        let joined = group.enumerated().flatMap { index, line in (index == 0 ? [] : [RichInline.lineBreak]) + line.inlines }
        switch first.kind {
        case .plain: return joined.isEmpty ? nil : .paragraph(joined)
        case .bulletedItem: return .list(.bulleted, items: group.map(item))
        case .numberedItem(let start): return .list(.numbered(start: start), items: group.map(item))
        case .quote: return .quote(joined.isEmpty ? [] : [.paragraph(joined)])
        case .heading(let level): return .heading(level, joined)
        case .code(let language): return .codeBlock(language, UserText(group.map(\.text).joined(separator: "\n")))
        }
    }

    /// One list item of a line.
    private static func item(_ line: ComposerLine) -> [RichBlock] {
        line.inlines.isEmpty ? [] : [.paragraph(line.inlines)]
    }
}

/// Markdown as visible input shortcuts in the composer, never a hidden conversion at send (ES 1.7.7,
/// RENDER-03, C98).
///
/// The composer calls these pure functions after each typed character, when no text is marked, and applies a
/// returned edit as one undo group, so one Undo restores the literal characters. Block shortcuts apply at the
/// start of a plain paragraph: `- ` or `* ` (bullet), `1. ` (numbered from the number), `>` (quote, at once),
/// a triple backtick (code block, at once) and one to six hashes followed by a space (headings). Inline shortcuts
/// are Slack's and apply when the closing delimiter is typed, at word boundaries only: `*x*` (and `**x**`) bold,
/// `_x_` italic, `~x~` (and `~~x~~`) struck, `` `x` `` code, and `[text](url)` for allowlisted schemes; inside
/// an open backtick span nothing but its closing backtick applies. URLs, Matrix identifiers, pills and code
/// spans are opaque, so `snake_case_name` and `https://x.org/a_b_c` stay literal; raw HTML, link
/// references, LaTeX and tables are never interpreted. Offsets are UTF-16 code units, as `NSTextStorage`
/// counts them.
///
/// ```swift
/// if case .format(let edit) = MarkdownShortcuts.inlineShortcut(in: paragraph, caret: caret, opaque: pills, settings: settings) {
///     composer.apply(edit)   // removes the delimiters and styles the content in one undo group
/// }
/// ```
package enum MarkdownShortcuts {
    /// The block shortcut that typing `typed` at the end of `paragraph` triggers; `paragraph` is the text of a
    /// plain paragraph up to and including the typed character (for Return, up to the caret without it).
    package static func blockShortcut(
        in paragraph: String, typed: Character, settings: ShortcutSettings
    ) -> BlockShortcutResult {
        guard case .enabled = settings.formatAsYouType else {
            return .literal
        }
        let units = Array(paragraph.utf16)
        switch typed {
        case " ":
            guard units.last == UInt16(UInt8(ascii: " ")) else {
                return .literal
            }
            let marker = String(decoding: units.dropLast(), as: UTF16.self)
            guard let block = blockKind(forMarker: marker, settings: settings) else {
                return .literal
            }
            return .convert(BlockShortcut(marker: 0..<units.count, block: block))
        case "`":
            guard paragraph == "```" else {
                return .literal
            }
            return .convert(BlockShortcut(marker: 0..<units.count, block: .codeBlock(.unspecified)))
        case ">":
            guard paragraph == ">" else {
                return .literal
            }
            return .convert(BlockShortcut(marker: 0..<units.count, block: .quote))
        case "\n":
            guard paragraph.hasPrefix("```") else {
                return .literal
            }
            let label = String(paragraph.dropFirst(3))
            guard label.isEmpty || (try? CodeLanguageName(label)) != nil else {
                return .literal
            }
            let language = (try? CodeLanguageName(label)).map(CodeLanguage.named) ?? .unspecified
            return .convert(BlockShortcut(marker: 0..<units.count, block: .codeBlock(language)))
        default:
            return .literal
        }
    }

    /// The inline shortcut that the character just typed before `caret` triggers in `paragraph`, the whole
    /// text of the caret's paragraph; `opaque` are the UTF-16 ranges of pills and code spans, to which the
    /// URLs and Matrix identifiers the scanner finds are added.
    package static func inlineShortcut(
        in paragraph: String, caret: Int, opaque: [Range<Int>], settings: ShortcutSettings, marks: InlineMarks = .slack
    ) -> InlineShortcutResult {
        guard case .enabled = settings.formatAsYouType else {
            return .literal
        }
        return InlineShortcutRules(paragraph: paragraph, caret: caret, opaque: opaque, marks: marks).match()
    }

    /// The document that typing `text` into an empty composer produces, shortcuts applied as typed; also
    /// "Paste as Formatted Markdown" (ES 1.7.7), which converts with the same subset.
    package static func document(typing text: String, settings: ShortcutSettings, startsParagraph: Bool = true) -> RichDocument {
        var work = TypingWork()
        return document(typing: text, settings: settings, startsParagraph: startsParagraph, work: &work)
    }

    /// Plain text pasted into a plain paragraph, read as Markdown the way Slack reads it: an empty paragraph between two
    /// blocks unless both are paragraphs, or `nil` when nothing converts and the text should land as it is.
    package static func document(pasting pasted: String, settings: ShortcutSettings, startsParagraph: Bool = true) -> RichDocument? {
        // A file's closing newline opens no empty line, as in Slack.
        let text = pasted.last?.isNewline == true ? String(pasted.dropLast()) : pasted
        guard case .enabled = settings.formatAsYouType else { return nil }
        var typist = ShortcutTypist(settings: settings, startsParagraph: startsParagraph, pasting: true)
        typist.type(text)
        let typed = typist.document()
        let literal = document(typing: text, settings: ShortcutSettings(formatAsYouType: .disabled, headings: settings.headings))
        guard typed != literal else {
            return nil
        }
        var blocks: [RichBlock] = []
        for block in typed.blocks {
            if let previous = blocks.last, !(isParagraph(previous) && isParagraph(block)), !hasBlankEdge(previous, leading: false), !hasBlankEdge(block, leading: true) {
                blocks.append(.paragraph([]))
            }
            blocks.append(block)
        }
        return RichDocument(blocks: blocks)
    }

    /// Consecutive plain lines are grouped, so an authored spacer may be inside a paragraph.
    private static func hasBlankEdge(_ block: RichBlock, leading: Bool) -> Bool {
        guard case .paragraph(let content) = block else { return false }
        return content.isEmpty || (leading ? content.first : content.last) == .lineBreak
    }

    /// Whether `block` is a paragraph.
    private static func isParagraph(_ block: RichBlock) -> Bool {
        if case .paragraph = block { return true }
        return false
    }

    /// The document of typing `text`, as `document(typing:settings:)`, adding the work the inline shortcut rules did
    /// to `work`, so a test can show each keystroke costs at most a window (C98).
    package static func document(typing text: String, settings: ShortcutSettings, startsParagraph: Bool = true, work: inout TypingWork) -> RichDocument {
        var typist = ShortcutTypist(settings: settings, startsParagraph: startsParagraph)
        typist.type(text)
        work.add(typist.work)
        return typist.document()
    }

    /// The block a marker typed before a space at a paragraph start turns the paragraph into.
    private static func blockKind(forMarker marker: String, settings: ShortcutSettings) -> ComposerBlock? {
        switch marker {
        case "-", "*":
            return .bulletedItem
        case ">":
            return .quote
        case "#", "##", "###", "####", "#####", "######":
            guard case .enabled = settings.headings, let level = HeadingLevel(rawValue: marker.count) else {
                return nil
            }
            return .heading(level)
        default:
            guard marker.hasSuffix("."), marker.count >= 2, marker.count <= 10 else {
                return nil
            }
            let digits = marker.dropLast()
            guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits),
                let start = try? ListStart(number)
            else {
                return nil
            }
            return .numberedItem(start)
        }
    }
}

/// What single inline marks mean: Slack's, as typed into the composer, or Markdown's, as pasted Markdown reads them.
package enum InlineMarks: Sendable, Hashable {
    /// `*x*` bold and `~x~` struck.
    case slack
    /// `*x*` italic; a single `~` is literal.
    case markdown
}

/// Which shortcuts the composer applies.
package struct ShortcutSettings: Sendable, Hashable {
    /// The "Format as you type" setting; off disables every shortcut.
    package let formatAsYouType: ShortcutSwitch
    /// Whether a space after a heading marker converts it. Room aliases such as `#room` stay literal.
    package let headings: ShortcutSwitch

    /// Settings.
    package init(formatAsYouType: ShortcutSwitch, headings: ShortcutSwitch) {
        self.formatAsYouType = formatAsYouType
        self.headings = headings
    }

    /// The composer's default shortcuts.
    package static let standard = ShortcutSettings(formatAsYouType: .enabled, headings: .enabled)
}

/// Whether a group of shortcuts is on.
package enum ShortcutSwitch: Sendable, Hashable {
    /// Applied.
    case enabled
    /// Not applied: the characters stay as typed.
    case disabled
}

/// What a typed character does to the paragraph's block.
package enum BlockShortcutResult: Sendable, Hashable {
    /// Nothing: the characters stay.
    case literal
    /// The marker is removed and the paragraph becomes another block.
    case convert(BlockShortcut)
}

/// A block shortcut to apply.
package struct BlockShortcut: Sendable, Hashable {
    /// The UTF-16 range of the marker (and its space) to delete.
    package let marker: Range<Int>
    /// The block the paragraph becomes.
    package let block: ComposerBlock
}

/// The blocks block shortcuts create.
package enum ComposerBlock: Sendable, Hashable {
    /// A bulleted list item.
    case bulletedItem
    /// A numbered list item; the list starts at the number typed.
    case numberedItem(ListStart)
    /// A quote.
    case quote
    /// A code block.
    case codeBlock(CodeLanguage)
    /// A heading.
    case heading(HeadingLevel)
    /// A divider, a horizontal rule on its own empty line.
    case divider
}

/// What a typed character does inline.
package enum InlineShortcutResult: Sendable, Hashable {
    /// Nothing: the characters stay.
    case literal
    /// The delimiters are removed and the content formatted.
    case format(InlineShortcut)
}

/// An inline shortcut to apply: delete `closing`, then `opening`, then format `content` (whose offsets are
/// before either deletion).
package struct InlineShortcut: Sendable, Hashable {
    /// The UTF-16 range of the opening delimiter.
    package let opening: Range<Int>
    /// The UTF-16 range of the closing delimiter, which ends at the caret.
    package let closing: Range<Int>
    /// The UTF-16 range of the formatted text, between the delimiters.
    package let content: Range<Int>
    /// The formatting.
    package let format: ShortcutFormat
}

/// The formatting an inline shortcut applies.
package enum ShortcutFormat: Sendable, Hashable {
    /// A character style.
    case style(InlineStyle)
    /// Triple asterisks enclose both styles.
    case boldItalic
    /// A link to the URL typed in `[text](url)`.
    case link(LinkURL)
}

internal import AppKit
internal import FabricCore
internal import FabricRichText

/// Reads composer text into lines: their block kinds and their inline content (the read half of
/// `ComposerSerializer`).
///
/// Lines end at a newline, a carriage return, a line separator or a paragraph separator. Within a line, runs of
/// equal `InlineFormat` merge into one inline whatever other attributes split them, styles nest in the shortcut
/// typist's fixed order (code innermost, bold outermost) inside the link, and each pill becomes a mention.
enum ComposerLineReader {
    /// The lines of `text`.
    static func lines(of text: NSAttributedString) -> [ComposerLine] {
        let string = text.string as NSString
        var lines: [ComposerLine] = []
        var start = 0
        var index = 0
        while index <= string.length {
            if index == string.length || isLineSeparator(string.character(at: index)) {
                lines.append(line(of: text, in: NSRange(location: start, length: index - start), separatorAt: index))
                if index < string.length { index += separatorLength(in: string, at: index) - 1 }
                start = index + 1
            }
            index += 1
        }
        return lines
    }

    /// A pasted CRLF is one ending even though it occupies two UTF-16 positions.
    static func separatorLength(in text: NSString, at index: Int) -> Int {
        text.character(at: index) == 0x0D && index + 1 < text.length && text.character(at: index + 1) == 0x0A ? 2 : 1
    }

    /// Whether a UTF-16 unit ends a line.
    static func isLineSeparator(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
    }

    /// One line: its kind from the block attribute of its first character (or of its separator when it is empty),
    /// then its runs.
    private static func line(of text: NSAttributedString, in range: NSRange, separatorAt separator: Int) -> ComposerLine {
        let probe = range.length > 0 ? range.location : separator
        let paragraph = ComposerRuns.paragraph(of: text, at: probe)
        let kind = ComposerLineKind(paragraph?.block)
        let depth = paragraph?.depth ?? 0
        var builder = InlineRunBuilder()
        for run in ComposerRuns.runs(of: text, in: range) {
            switch run.attachment {
            case .pill(let pill):
                for _ in 0..<run.range.length {
                    builder.append(pill: pill)
                }
            case .emote(let emote):
                for _ in 0..<run.range.length {
                    builder.append(emote: emote)
                }
            case .linkChip(let url):
                for _ in 0..<run.range.length {
                    builder.append(linkChip: url)
                }
            case .none: builder.append(run.text, format: run.format)
            case .other: break
            }
        }
        switch kind {
        case .code:
            return ComposerLine(
                kind: kind, inlines: builder.plainText.isEmpty ? [] : [.text(builder.plainText)], text: builder.plainText, quoted: paragraph?.quoted == true)
        case .plain, .quote, .heading, .bulletedItem, .numberedItem, .rule:
            return ComposerLine(kind: kind, inlines: builder.inlines(), text: builder.plainText, depth: depth, quoted: paragraph?.quoted == true)
        }
    }
}

/// Collects one line's runs, merging neighbours of equal format.
private struct InlineRunBuilder {
    /// Finished inlines.
    private var finished: [RichInline] = []
    /// The text of the run being collected and its format.
    private var pending = ""
    /// The format of `pending`.
    private var pendingFormat = InlineFormat.plain
    /// The line's visible text.
    private(set) var plainText = ""

    /// Adds text in `format`.
    mutating func append(_ text: String, format: InlineFormat) {
        guard !text.isEmpty else {
            return
        }
        if format != pendingFormat {
            flush()
            pendingFormat = format
        }
        pending += text
        plainText += text
    }

    /// Adds a pill.
    mutating func append(pill: PillValue) {
        flush()
        finished.append(pill.inline)
        plainText += pill.displayText
    }

    /// Adds a link chip: the link, its address as its text.
    mutating func append(linkChip url: LinkURL) {
        flush()
        finished.append(.link(url, [.text(url.rawValue)]))
        plainText += url.rawValue
    }

    /// Adds a custom emote; the line's visible text holds its alt text, as a received emote's does.
    mutating func append(emote: EmoteValue) {
        flush()
        finished.append(emote.inline)
        plainText += emote.alt
    }

    /// The line's inlines.
    mutating func inlines() -> [RichInline] {
        flush()
        return finished
    }

    /// Finishes the pending run.
    private mutating func flush() {
        guard !pending.isEmpty else {
            return
        }
        finished.append(Self.inline(pending, format: pendingFormat))
        pending = ""
    }

    /// Text with its format applied: styles nested in the shortcut typist's order, the link outermost.
    private static func inline(_ text: String, format: InlineFormat) -> RichInline {
        let order: [InlineStyle] = [.code, .strikethrough, .italic, .underline, .superscript, .subscript, .bold]
        let styled = order.filter(format.styles.contains).reduce(RichInline.text(text)) { inner, style in .styled(style, [inner]) }
        guard let url = format.link else {
            return styled
        }
        return .link(url, [styled])
    }
}

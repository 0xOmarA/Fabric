/// The growing built text: appends pieces with their attributes, records spans and closes paragraphs.
///
/// Paragraph separators are written lazily: closing a paragraph only marks a separator as pending, and the next
/// append writes it. So the text never ends with a separator, an empty paragraph (a block whose content
/// sanitised to nothing) leaves no trace, and a span opened with `markStart()` never includes the separator in
/// front of it.
struct TextAccumulator {
    /// The text so far.
    private var text = ""
    /// `text`'s length in UTF-16 units.
    private var length = 0
    /// Attribute runs so far.
    private var runs: [AttributeRun] = []
    /// Spans so far.
    private var spans: [Span] = []
    /// Closed paragraphs.
    private var paragraphs: [ParagraphSpec] = []
    /// How many paragraphs are closed so far.
    var paragraphCount: Int { paragraphs.count }
    /// Where the open paragraph starts.
    private var paragraphStart = 0
    /// The open paragraph's direction, once a strong character has been appended.
    private var direction: TextDirection?
    /// The separator the next append writes first.
    private var separator: PendingSeparator = .none
    /// Space above the first paragraph.
    var leadingSpace = 0.0
    /// Space below the last paragraph.
    var trailingSpace = 0.0
    var hasWidthDependentFormula = false

    /// An empty text.
    init() {}

    /// Appends `piece` with `attributes` to the open paragraph.
    mutating func append(_ piece: String, _ attributes: TextAttributes) {
        guard !piece.isEmpty else {
            return
        }
        writePendingSeparator()
        if direction == nil {
            direction = TextDirection.strongDirection(of: piece.unicodeScalars)
        }
        let count = piece.utf16.count
        addRun(length..<(length + count), attributes)
        text += piece
        length += count
    }

    /// The offset where content appended next starts, for a span that is about to be written.
    mutating func markStart() -> Int {
        writePendingSeparator()
        return length
    }

    /// Records a span from `start` to the current end, unless nothing was appended since.
    mutating func addSpan(_ kind: SpanKind, from start: Int) {
        guard length > start else {
            return
        }
        spans.append(Span(range: start..<length, kind: kind))
    }

    /// Closes the open paragraph with `format`; the separator that follows it carries `separatorAttributes`.
    ///
    /// A rule is recorded even though it has no text; any other paragraph with no content is dropped.
    mutating func closeParagraph(_ format: ParagraphFormat, separatorAttributes: TextAttributes) {
        switch format.role {
        case .rule:
            writePendingSeparator()
            paragraphs.append(ParagraphSpec(range: length..<length, format: format, direction: .leftToRight))
        case .text, .emojiOnly, .listItem, .code, .tableRow:
            guard case .none = separator, length > paragraphStart else {
                return
            }
            paragraphs.append(ParagraphSpec(range: paragraphStart..<length, format: format, direction: direction ?? .leftToRight))
        }
        separator = .pending(separatorAttributes)
        direction = nil
    }

    /// The finished content.
    func finish() -> BuiltContent {
        BuiltContent(text: text, paragraphs: paragraphs, runs: runs, spans: spans, leadingSpace: leadingSpace,
                     trailingSpace: trailingSpace, hasWidthDependentFormula: hasWidthDependentFormula)
    }

    /// Writes the pending separator, if any, as the last character of the paragraph it ends.
    private mutating func writePendingSeparator() {
        guard case .pending(let attributes) = separator else {
            return
        }
        addRun(length..<(length + 1), attributes)
        text += "\n"
        length += 1
        if var last = paragraphs.popLast() {
            last.range = last.range.lowerBound..<length
            paragraphs.append(last)
        }
        paragraphStart = length
        separator = .none
    }

    /// Adds a run, merging it into the previous one when it continues it with equal attributes.
    private mutating func addRun(_ range: Range<Int>, _ attributes: TextAttributes) {
        guard var last = runs.popLast() else {
            runs.append(AttributeRun(range: range, attributes: attributes))
            return
        }
        if last.attributes == attributes, last.range.upperBound == range.lowerBound {
            last.range = last.range.lowerBound..<range.upperBound
            runs.append(last)
        } else {
            runs.append(last)
            runs.append(AttributeRun(range: range, attributes: attributes))
        }
    }
}

/// Whether a paragraph separator waits to be written.
private enum PendingSeparator {
    /// No paragraph has been closed since the last append.
    case none
    /// A paragraph was closed; the separator carries these attributes.
    case pending(TextAttributes)
}

package import AppKit

/// Draws a timeline row's short texts (ES 1.8.5): the sender and time line, a one-line summary, the reactions line
/// and the thread summary, each at the position the row computed, truncated at the tail.
///
/// It is a plain drawing view: no text fields, no Auto Layout, and no accessibility element of its own, because the
/// row's single element already reads these texts in its label (ES 1.8.9).
package final class RowTextView: NSView {
    /// The texts drawn, with their frames in this view.
    private var lines: [RowLine] = []

    /// An empty view.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Lines are placed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The texts drawn (tests read them back).
    package var shownLines: [RowLine] {
        lines
    }

    /// Replaces the texts.
    package func show(_ lines: [RowLine]) {
        guard lines != self.lines else {
            return
        }
        self.lines = lines
        needsDisplay = true
    }

    /// Draws each line in its frame, truncating at the tail.
    package override func draw(_ dirtyRect: NSRect) {
        for line in lines where line.frame.intersects(dirtyRect) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = line.alignment.textAlignment
            let attributes: [NSAttributedString.Key: Any] = [
                .font: line.style.font, .foregroundColor: line.style.color, .paragraphStyle: paragraph,
            ]
            (line.text as NSString).draw(with: line.frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        }
    }
}

/// One short text of a row and where it goes.
nonisolated package struct RowLine: Equatable {
    /// The text.
    package let text: String
    /// Its frame in the row.
    package let frame: NSRect
    /// How it looks.
    package let style: RowLineStyle
    /// How it aligns in its frame.
    package let alignment: RowLineAlignment

    /// A line from its parts.
    package init(text: String, frame: NSRect, style: RowLineStyle, alignment: RowLineAlignment = .leading) {
        self.text = text
        self.frame = frame
        self.style = style
        self.alignment = alignment
    }
}

/// The looks of a row's short texts, from the system's semantic fonts and colours.
nonisolated package enum RowLineStyle: Equatable {
    /// The sender's name.
    case sender
    /// The time and other secondary details.
    case secondary
    /// A one-line row's text.
    case summary
    /// A centred separator.
    case separator
    /// The read marker's label.
    case marker

    /// The font.
    var font: NSFont {
        switch self {
        case .sender: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        case .secondary, .separator, .marker: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        case .summary: NSFont.systemFont(ofSize: NSFont.systemFontSize)
        }
    }

    /// The colour, resolved at draw time for the current appearance.
    var color: NSColor {
        switch self {
        case .sender: LegacyStyle.color(.label)
        case .secondary, .separator: LegacyStyle.color(.secondaryLabel)
        case .summary: LegacyStyle.color(.secondaryLabel)
        case .marker: LegacyStyle.color(.failure)
        }
    }
}

/// How a line aligns.
nonisolated package enum RowLineAlignment: Equatable {
    /// At the leading edge.
    case leading
    /// Centred.
    case center
    /// At the trailing edge.
    case trailing

    /// The paragraph alignment.
    var textAlignment: NSTextAlignment {
        switch self {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        }
    }
}

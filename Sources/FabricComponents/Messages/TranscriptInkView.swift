package import AppKit

/// Draws a transcript row's short texts and marks (ES 1.8.5; DESIGN C40, C45, C46, C48): the name row, a system row's
/// sentence, the New line, reaction pills, the replies bar and the status line,
/// each at the position the row computed, text truncated at the tail.
///
/// It is a plain drawing view: no text fields, no Auto Layout, and no accessibility element of its own, because the
/// row's single element already reads these texts in its label (ES 1.8.9). Colours are design roles resolved while
/// drawing, so a change of appearance redraws them in the new one. The row gives every frame from the left edge; in a
/// right-to-left language the view draws each line and mark at its mirror across the view (DESIGN.md 3.0, C40: the
/// row mirrors as a whole), a line's text aligned to the line's leading edge, its right one.
package class TranscriptInkView<Line: TranscriptInkLine, Mark: TranscriptInkMark>: NSView {
    /// The texts drawn, with their frames in this view.
    private var lines: [Line] = []
    /// The marks drawn under the texts.
    private var marks: [Mark] = []
    /// Ink placed over interactive rows can let the pointer pass through.
    package var takesPointer = true
    /// Whether the states hover and keyboard selection reveal are drawn: a continuation's gutter time and the hover fill
    /// over an open thread's root. The row lays them out once, revealed; hover only switches whether they draw, so a
    /// pointer moving over the transcript lays nothing out and redraws only the rows whose hover changed.
    package var reveal = RowReveal.resting {
        didSet {
            if reveal != oldValue, lines.contains(where: \.showsOnReveal) || marks.contains(where: \.showsOnReveal) {
                needsDisplay = true
            }
        }
    }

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

    package override func hitTest(_ point: NSPoint) -> NSView? {
        takesPointer ? super.hitTest(point) : nil
    }

    /// The texts drawn, at the frames they are drawn in (tests and the render sidecar read them back).
    package var shownLines: [Line] {
        let drawn = reveal == .revealed ? lines : lines.filter { !$0.showsOnReveal }
        return userInterfaceLayoutDirection == .rightToLeft ? drawn.map { $0.placed(at: mirrored($0.frame)) } : drawn
    }

    /// The marks drawn, at the frames they are drawn in (tests read them back).
    package var shownMarks: [Mark] {
        let drawn = reveal == .revealed ? marks : marks.filter { !$0.showsOnReveal }
        return userInterfaceLayoutDirection == .rightToLeft ? drawn.map { $0.placed(at: mirrored($0.frame)) } : drawn
    }

    /// Reflects a prepared frame across the width of the transcript row.
    private func mirrored(_ frame: CGRect) -> CGRect {
        CGRect(x: bounds.minX + bounds.maxX - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    /// The direction changed: the lines and marks are drawn at their mirrors.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            needsDisplay = true
        }
    }

    /// Replaces the texts and marks.
    package func show(_ lines: [Line], marks: [Mark] = []) {
        guard lines != self.lines || marks != self.marks else {
            return
        }
        self.lines = lines
        self.marks = marks
        needsDisplay = true
    }

    /// Draws each mark, then each line in its frame, truncating at the tail.
    package override func draw(_ dirtyRect: NSRect) {
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        for mark in shownMarks where mark.frame.insetBy(dx: -TranscriptInkMetrics.stroke, dy: -TranscriptInkMetrics.stroke).intersects(dirtyRect) {
            mark.paint.draw(in: mark.frame)
        }
        for line in shownLines where line.frame.intersects(dirtyRect) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = line.alignment.textAlignment(rightToLeft: rightToLeft)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: line.font, .foregroundColor: line.ink, .paragraphStyle: paragraph,
            ]
            if let baseline = line.baseline {
                draw(line, on: baseline, attributes: attributes, rightToLeft: rightToLeft)
            } else {
                (line.text as NSString).draw(with: line.frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
            }
        }
    }

    /// Draws a line of the history keys notice on its shared baseline, rounded to the nearest backing pixel.
    private func draw(_ line: Line, on baseline: CGFloat, attributes: [NSAttributedString.Key: Any], rightToLeft: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: attributes))
        let drawn: CTLine
        if CTLineGetTypographicBounds(text, nil, nil, nil) > Double(line.frame.width) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            drawn = CTLineCreateTruncatedLine(text, Double(line.frame.width), line.truncatesInMiddle ? .middle : .end, ellipsis) ?? ellipsis
        } else {
            drawn = text
        }
        let offset = CTLineGetPenOffsetForFlush(drawn, rightToLeft ? 1 : 0, Double(line.frame.width))
        var backing = convertToBacking(NSPoint(x: line.frame.minX, y: baseline))
        backing.y = backing.y.rounded()
        let y = convertFromBacking(backing).y
        context.saveGState()
        context.clip(to: line.frame)
        context.translateBy(x: line.frame.minX + CGFloat(offset), y: y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(drawn, context)
        context.restoreGState()
    }
}

/// A prepared text line in the transcript canvas.
nonisolated package protocol TranscriptInkLine: Equatable {
    /// The words to draw.
    var text: String { get }
    /// Its left-to-right frame.
    var frame: CGRect { get }
    /// The resolved typeface.
    var font: NSFont { get }
    /// The resolved text colour.
    var ink: NSColor { get }
    /// Horizontal alignment in the frame.
    var alignment: RowLineAlignment { get }
    /// Optional explicit baseline.
    var baseline: CGFloat? { get }
    /// Whether the line is visible only during hover or keyboard selection.
    var showsOnReveal: Bool { get }
    /// Whether to keep the suffix when the text does not fit.
    var truncatesInMiddle: Bool { get }
    /// Retains the content in a reflected frame.
    func placed(at frame: CGRect) -> Self
}

extension TranscriptInkLine {
    nonisolated package var truncatesInMiddle: Bool { false }
}

/// A prepared mark under the transcript's text.
nonisolated package protocol TranscriptInkMark: Equatable {
    /// The mark's left-to-right frame.
    var frame: CGRect { get }
    /// Whether the mark is visible only during hover or keyboard selection.
    var showsOnReveal: Bool { get }
    /// The mark's resolved paint.
    @MainActor var paint: TranscriptMarkPaint { get }
    /// Retains the content in a reflected frame.
    func placed(at frame: CGRect) -> Self
}

/// How a line aligns.
nonisolated package enum RowLineAlignment: Equatable {
    /// At the leading edge.
    case leading
    /// Centred.
    case center
    /// At the trailing edge.
    case trailing

    /// The paragraph alignment in a line laid out left to right, or right to left (leading and trailing swap).
    func textAlignment(rightToLeft: Bool) -> NSTextAlignment {
        switch self {
        case .leading: rightToLeft ? .right : .natural
        case .center: .center
        case .trailing: rightToLeft ? .left : .right
        }
    }
}

/// Whether the transcript shows the gutter details revealed by hover or keyboard selection.
nonisolated package enum RowReveal: Sendable, Equatable {
    /// The row is at rest.
    case resting
    /// The row is hovered or selected.
    case revealed
}

/// The border used by transcript rules and message marks.
nonisolated package enum TranscriptInkMetrics {
    /// A transcript outline's stroke in points.
    static let stroke: CGFloat = 1
}

/// The resolved paint for a transcript mark.
package enum TranscriptMarkPaint {
    /// A fill or outline behind the row's content.
    case rounded(radius: CGFloat, fill: NSColor?, edge: NSColor?)
    /// A picture under the upload progress badge and bar, clipped to the tile.
    case picture(CGImage, radius: CGFloat)
    /// A line-drawn glyph from the host's symbol catalogue.
    case glyph(size: CGSize, ink: NSColor, draw: (CGContext, CGRect) -> Void)
    /// A stroked circle.
    case ring(width: CGFloat, ink: NSColor)
    /// A native template symbol tinted with the supplied colour.
    case symbol(NSImage?, ink: NSColor)

    /// Draws a mark at its measured frame in the row.
    @MainActor
    func draw(in frame: CGRect) {
        switch self {
        case .rounded(let radius, let fill, let edge):
            if let fill {
                fill.setFill()
                NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
            }
            if let edge {
                edge.setStroke()
                let half = TranscriptInkMetrics.stroke / 2
                let corners = max(radius - half, 0)
                let path = NSBezierPath(roundedRect: frame.insetBy(dx: half, dy: half), xRadius: corners, yRadius: corners)
                path.lineWidth = TranscriptInkMetrics.stroke
                path.stroke()
            }
        case .picture(let image, let radius):
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).addClip()
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: frame.size))
            context.restoreGState()
        case .glyph(let size, let ink, let draw):
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let target = CGRect(
                x: (frame.midX - size.width / 2).rounded(), y: (frame.midY - size.height / 2).rounded(),
                width: size.width, height: size.height)
            context.saveGState()
            ink.setStroke()
            ink.setFill()
            draw(context, target)
            context.restoreGState()
        case .ring(let width, let ink):
            ink.setStroke()
            let ring = NSBezierPath(ovalIn: frame.insetBy(dx: width / 2, dy: width / 2))
            ring.lineWidth = width
            ring.stroke()
        case .symbol(let image, let ink):
            guard let image else { return }
            let size = image.size
            let target = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
            let tinted = NSImage(size: size, flipped: false) { @Sendable rect in
                image.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

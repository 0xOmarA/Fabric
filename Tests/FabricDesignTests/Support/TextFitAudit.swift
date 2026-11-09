import AppKit
import FabricUI
import Foundation

/// Whether every text a window draws fits the space its view gives it (DESIGN.md 5.6 "text clipped, overlapping or
/// illegible" is a blocker; set G's long German strings, W13.2): read from the live views of a render, since a text that
/// does not fit is cut where the view ends, and the sidecar records the frame, not the width the text wanted.
///
/// - A one-line label, button, row line or field placeholder fits when the width its font needs is at most its frame's
///   (a truncated label draws "…", so its meaning is cut as surely as a clipped one); a wrapping label fits when the
///   height it needs at its width is at most its frame's.
/// - A view is checked only while it is shown: not hidden, not transparent, inside the window and not scrolled out of
///   its clip view. A row of a list or a transcript scrolled half out of its clip view is scrolling, not clipping.
/// - Two texts overlap when the frames their text takes (the text's own width inside its view, placed by its
///   alignment) intersect by more than half a point both ways, unless one view contains the other.
///
/// ```swift
/// let findings = TextFitAudit.findings(in: window)
/// #expect(findings.isEmpty, "\(findings)")
/// ```
@MainActor
enum TextFitAudit {
    /// The tolerance, in points: AppKit's text measurements round to fractions of a point.
    static let tolerance: CGFloat = 0.5

    /// Every text of `window` that does not fit its view or overlaps another text.
    static func findings(in window: NSWindow) -> [TextFitFinding] {
        guard let root = FrameView.of(window) else {
            return []
        }
        var texts: [ShownText] = []
        collect(root, into: &texts)
        var findings = texts.compactMap { $0.misfit }
        for (index, first) in texts.enumerated() {
            for second in texts[(index + 1)...] where overlap(first, second) {
                findings.append(
                    TextFitFinding(
                        kind: .overlaps(second.text), text: first.text, view: first.viewName, frame: first.inked, wanted: second.inked.width,
                        formatted: first.formatted || second.formatted))
            }
        }
        return findings
    }

    /// The sentences the window's rows draw (each shown `RowTextView` line of a system row, `summary`), in view order.
    static func rowSentences(in window: NSWindow) -> [String] {
        guard let root = FrameView.of(window) else {
            return []
        }
        var texts: [ShownText] = []
        collect(root, into: &texts)
        return texts.filter(\.sentence).map(\.text)
    }

    /// Collects the texts `view` and its subviews show.
    private static func collect(_ view: NSView, into texts: inout [ShownText]) {
        guard !view.isHidden, view.alphaValue > 0.01 else {
            return
        }
        texts += shownTexts(of: view)
        if view is NSTextField || view is NSButton {
            return
        }
        for subview in view.subviews {
            collect(subview, into: &texts)
        }
    }

    /// The texts `view` draws itself, each with what it needs; none while it is out of sight.
    private static func shownTexts(of view: NSView) -> [ShownText] {
        guard let window = ViewTreeIsland.window(of: view), isInSight(view) else {
            return []
        }
        let name = String(describing: type(of: view)) + (view.identifier.map { " \($0.rawValue)" } ?? "")
        if let field = view as? NSTextField, let cell = field.cell, !field.stringValue.isEmpty {
            let bounds = field.bounds
            let wraps = cell.wraps && field.maximumNumberOfLines != 1
            let wrapped = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: bounds.width, height: CGFloat.greatestFiniteMagnitude))
            let need = wraps ? NSSize(width: bounds.width, height: wrapped.height) : NSSize(width: oneLineWidth(of: field), height: bounds.height)
            return [ShownText(view: field, viewName: name, text: field.stringValue, available: bounds.size, needed: need, window: window, alignment: field.alignment)]
        }
        if let field = view as? NSTextField, let cell = field.cell, let placeholder = field.placeholderAttributedString ?? field.placeholderString.map({
            NSAttributedString(string: $0, attributes: [.font: field.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)])
        }), !placeholder.string.isEmpty {
            let text = (cell as? NSSearchFieldCell)?.searchTextRect(forBounds: field.bounds) ?? cell.titleRect(forBounds: field.bounds)
            let need = NSSize(width: placeholder.size().width + 2 * TextFieldPadding.horizontal, height: text.height)
            return [
                ShownText(
                    view: field, viewName: name, text: placeholder.string, available: text.size, needed: need, window: window, alignment: field.alignment,
                    origin: text.origin)
            ]
        }
        if let button = view as? NSButton, let cell = button.cell, !button.title.isEmpty, button.imagePosition != .imageOnly,
            !NSStringFromClass(type(of: button)).hasPrefix("_NSTheme")
        {
            let title = cell.titleRect(forBounds: button.bounds)
            let width = button.attributedTitle.size().width
            return [
                ShownText(
                    view: button, viewName: name, text: button.title, available: title.size, needed: NSSize(width: width, height: title.height),
                    window: window, alignment: .center, origin: title.origin)
            ]
        }
        if let row = view as? RowTextView {
            return row.shownLines.filter { !$0.text.isEmpty }.map { line in
                let width = NSAttributedString(string: line.text, attributes: [.font: line.style.font]).size().width
                return ShownText(
                    view: row, viewName: name, text: line.text, available: line.frame.size, needed: NSSize(width: width, height: line.frame.height),
                    window: window, alignment: .natural, origin: line.frame.origin, formatted: [.separator, .gutterTime].contains(line.style),
                    sentence: line.style == .summary)
            }
        }
        return []
    }

    /// The width a one-line field needs for its text to show whole: the text's advance, plus the padding a truncating
    /// field keeps (it cuts the text to "…" once it reaches its padding, `TextFieldPadding`), or, for a clipping field (a
    /// label's default), the padding on the side its alignment starts from, since it draws into its padding and cuts
    /// only at its frame: a centred label shows whole while its text is no wider than its frame. Its fitting width is no
    /// measure of this: AppKit pads it past what the label draws (W13.2: German's "Erwähnungen" fits 75 pt there and draws
    /// whole, 67 pt of ink, in the rail's 72).
    private static func oneLineWidth(of field: NSTextField) -> CGFloat {
        let advance = field.attributedStringValue.size().width
        switch field.lineBreakMode {
        case .byClipping, .byWordWrapping, .byCharWrapping:
            return field.alignment == .center ? advance : advance + TextFieldPadding.horizontal
        default:
            return advance + 2 * TextFieldPadding.horizontal
        }
    }

    /// Whether `view` is inside its window and not scrolled out of its clip view.
    private static func isInSight(_ view: NSView) -> Bool {
        let visible = view.visibleRect
        return visible.width > tolerance && visible.height > tolerance
    }

    /// Whether `first` and `second` overlap: their inked frames intersect by more than the tolerance both ways, neither
    /// view contains the other, and both scroll with the same scroll view (or with none): a transcript row passing under
    /// the conversation's header is scrolling, not overlapping.
    private static func overlap(_ first: ShownText, _ second: ShownText) -> Bool {
        guard first.view !== second.view, !first.view.isDescendant(of: second.view), !second.view.isDescendant(of: first.view),
            first.view.enclosingScrollView === second.view.enclosingScrollView
        else {
            return false
        }
        let shared = first.inked.intersection(second.inked)
        return !shared.isNull && shared.width > tolerance && shared.height > tolerance
    }
}

/// One text a view shows, with the space it has and the space it needs.
@MainActor
private struct ShownText {
    /// The view.
    let view: NSView
    /// The view's class and identifier.
    let viewName: String
    /// The text.
    let text: String
    /// The size the view gives it.
    let available: NSSize
    /// The size its font needs.
    let needed: NSSize
    /// Where the text is drawn in window points (top-left origin): its own width inside the view's frame, placed by its
    /// alignment.
    let inked: NSRect
    /// Whether the locale's formatter wrote it: a date divider's label or a time in the transcript's gutter.
    let formatted: Bool
    /// Whether it is a system row's sentence.
    let sentence: Bool

    /// A text of `view` at `origin` in the view (its bounds' origin when nil).
    init(
        view: NSView, viewName: String, text: String, available: NSSize, needed: NSSize, window: NSWindow, alignment: NSTextAlignment,
        origin: NSPoint? = nil, formatted: Bool = false, sentence: Bool = false
    ) {
        self.formatted = formatted
        self.sentence = sentence
        self.view = view
        self.viewName = viewName
        self.text = text
        self.available = available
        self.needed = needed
        let local = NSRect(origin: origin ?? view.bounds.origin, size: available)
        let width = min(needed.width, available.width)
        let rightToLeft = view.userInterfaceLayoutDirection == .rightToLeft
        let x: CGFloat =
            switch alignment {
            case .center: local.midX - width / 2
            case .right: local.maxX - width
            case .left: local.minX
            default: rightToLeft ? local.maxX - width : local.minX
            }
        let inView = NSRect(x: x, y: local.minY, width: width, height: local.height)
        let inWindow = view.convert(inView, to: nil)
        let height = FrameView.of(window)?.bounds.height ?? window.frame.height
        inked = NSRect(x: inWindow.minX, y: height - inWindow.maxY, width: inWindow.width, height: inWindow.height)
    }

    /// The finding for this text when it does not fit its view.
    var misfit: TextFitFinding? {
        if needed.width > available.width + TextFitAudit.tolerance {
            return TextFitFinding(kind: .tooWide(available: available.width), text: text, view: viewName, frame: inked, wanted: needed.width, formatted: formatted)
        }
        if needed.height > available.height + TextFitAudit.tolerance {
            return TextFitFinding(kind: .tooTall(available: available.height), text: text, view: viewName, frame: inked, wanted: needed.height, formatted: formatted)
        }
        return nil
    }
}

/// A text that does not fit, or that overlaps another.
struct TextFitFinding: Sendable, Equatable, CustomStringConvertible {
    /// What is wrong.
    let kind: TextFitKind
    /// The text.
    let text: String
    /// The view drawing it.
    let view: String
    /// Where it is drawn, in window points.
    let frame: NSRect
    /// The width (or height) it needs.
    let wanted: CGFloat
    /// Whether the locale's formatter wrote the text (or, for an overlap, either text).
    let formatted: Bool

    /// One line for a failure message.
    var description: String {
        let place = "at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
        switch kind {
        case .tooWide(let available): return "\"\(text)\" (\(view)) needs \(Int(wanted.rounded(.up))) pt, has \(Int(available)) pt, \(place)"
        case .tooTall(let available): return "\"\(text)\" (\(view)) needs \(Int(wanted.rounded(.up))) pt of height, has \(Int(available)) pt, \(place)"
        case .overlaps(let other): return "\"\(text)\" (\(view)) overlaps \"\(other)\" \(place)"
        }
    }
}

/// What is wrong with a text.
enum TextFitKind: Sendable, Equatable {
    /// One line wider than its view: cut or truncated.
    case tooWide(available: CGFloat)
    /// Wrapped text taller than its view: its last lines cut.
    case tooTall(available: CGFloat)
    /// It overlaps the text named.
    case overlaps(String)
}

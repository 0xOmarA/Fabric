import AppKit
import CoreText
import FabricTestHarness
import FabricUI
import Foundation

/// Whether every text a window draws fits the space its view gives it (DESIGN.md 5.6 "text clipped, overlapping or
/// illegible" is a blocker; set G's long German strings, W13.2): read from the live views of a render, since a text that
/// does not fit is cut where the view ends, and the sidecar records the frame, not the width the text wanted.
///
/// - A one-line label, button, row line or field placeholder fits when the width its font needs is at most its frame's
///   (a truncated label draws "…", so its meaning is cut as surely as a clipped one); a wrapping label fits when the
///   height it needs at its width is at most its frame's.
/// - A text is drawn where it shows: inside its own view (a view's drawing is cut at its bounds), inside every ancestor
///   that clips (`clipsToBounds`, a layer that masks to its bounds) and inside the window. A text drawn anywhere else
///   is not seen at all, so it is the worst cut there is: a header title laid out at x = -9,911, or a tab whose cell
///   draws its title outside the tab (W13.2's Arabic S1). Hosted SwiftUI's texts (`DrawnTextReader`) are held to the
///   window the same way.
/// - A shown view that has text and was squeezed under a point wide or tall shows none of it (a long neighbour that
///   collapsed it under Auto Layout).
/// - A view is checked while it is shown: not hidden and not transparent. Inside a scroll view, a row scrolled out of
///   its clip view is skipped, and a row scrolled half out of it is scrolling, not clipping, so a clip view's content
///   is not held to the clip view or the window.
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
        collect(root, room: root.convert(root.bounds, to: nil), inScroll: false, into: &texts)
        var findings = texts.compactMap { $0.misfit }
        for (index, first) in texts.enumerated() {
            for second in texts[(index + 1)...] where overlap(first, second) {
                findings.append(
                    TextFitFinding(
                        kind: .overlaps(second.text), text: first.text, view: first.viewName, frame: first.inked, wanted: second.inked.width,
                        formatted: first.formatted || second.formatted))
            }
        }
        return findings + hostedFindings(in: window, root: root)
    }

    /// The hosted SwiftUI texts of `window` (`DrawnTextReader`, a container's label and a field's placeholder left out:
    /// the view walk measures placeholders) that are drawn outside the window or squeezed under a point.
    private static func hostedFindings(in window: NSWindow, root: NSView) -> [TextFitFinding] {
        let bounds = NSRect(origin: .zero, size: root.bounds.size)
        let hosted = DrawnTextReader.texts(of: window).filter { $0.role != NSAccessibility.Role.group.rawValue && $0.role != DrawnTextReader.placeholderRole }
        return hosted.compactMap { drawn in
            let frame = NSRect(x: drawn.frame.x, y: drawn.frame.y, width: drawn.frame.width, height: drawn.frame.height)
            let name = "SwiftUI \(drawn.role)"
            if frame.width < collapsed || frame.height < collapsed {
                return TextFitFinding(kind: .collapsed, text: drawn.text, view: name, frame: frame, wanted: 0, formatted: false)
            }
            guard bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(frame) else {
                return TextFitFinding(kind: .drawnOutside(bounds), text: drawn.text, view: name, frame: frame, wanted: frame.width, formatted: false)
            }
            return nil
        }
    }

    /// The sentences the window's rows draw (each shown `RowTextView` line of a system row, `summary`), in view order.
    static func rowSentences(in window: NSWindow) -> [String] {
        guard let root = FrameView.of(window) else {
            return []
        }
        var texts: [ShownText] = []
        collect(root, room: root.convert(root.bounds, to: nil), inScroll: false, into: &texts)
        return texts.filter(\.sentence).map(\.text)
    }

    /// The width or height, in points, under which a view shows none of its text.
    static let collapsed: CGFloat = 1

    /// Collects the texts `view` and its subviews show. `room` is the part of the window, in window coordinates, that
    /// `view`'s ancestors leave it: the window, cut by each ancestor that clips. A clip view's content starts again
    /// unbounded (`inScroll`): where it scrolled to is the scroll view's business, not a cut.
    private static func collect(_ view: NSView, room: NSRect, inScroll: Bool, into texts: inout [ShownText]) {
        guard !view.isHidden, view.alphaValue > 0.01 else {
            return
        }
        let own = view.convert(view.bounds, to: nil).intersection(room)
        texts += shownTexts(of: view, room: own, inScroll: inScroll)
        if view is NSTextField || view is NSButton {
            return
        }
        let isClip = view is NSClipView
        let clips = view.clipsToBounds || view.layer?.masksToBounds == true
        for subview in view.subviews {
            collect(subview, room: isClip ? .infinite : clips ? own : room, inScroll: inScroll || isClip, into: &texts)
        }
    }

    /// The texts `view` draws itself, each with what it needs and the part of the window it may draw in (`room`); none
    /// while it is scrolled out of its clip view.
    private static func shownTexts(of view: NSView, room: NSRect, inScroll: Bool) -> [ShownText] {
        guard let window = ViewTreeIsland.window(of: view), !(inScroll && isScrolledOut(view)) else {
            return []
        }
        let name = String(describing: type(of: view)) + (view.identifier.map { " \($0.rawValue)" } ?? "")
        if let field = view as? NSTextField, let cell = field.cell, !field.stringValue.isEmpty {
            let bounds = field.bounds
            let wraps = cell.wraps && field.maximumNumberOfLines != 1
            let wrapped = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: bounds.width, height: CGFloat.greatestFiniteMagnitude))
            let need = wraps ? NSSize(width: bounds.width, height: wrapped.height) : NSSize(width: oneLineWidth(of: field), height: bounds.height)
            let lines = bounds.insetBy(dx: TextFieldPadding.horizontal, dy: 0)
            let ink = wraps ? lines : self.ink(of: field.attributedStringValue, in: lines, alignment: field.alignment, view: field)
            return [
                ShownText(
                    view: field, viewName: name, text: field.stringValue, available: bounds.size, needed: need, ink: ink, window: window, room: room,
                    alignment: field.alignment)
            ]
        }
        if let field = view as? NSTextField, let cell = field.cell, let placeholder = field.placeholderAttributedString ?? field.placeholderString.map({
            NSAttributedString(string: $0, attributes: [.font: field.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)])
        }), !placeholder.string.isEmpty {
            let text = (cell as? NSSearchFieldCell)?.searchTextRect(forBounds: field.bounds) ?? cell.titleRect(forBounds: field.bounds)
            let need = NSSize(width: placeholder.size().width + 2 * TextFieldPadding.horizontal, height: text.height)
            let ink = self.ink(of: placeholder, in: text.insetBy(dx: TextFieldPadding.horizontal, dy: 0), alignment: field.alignment, view: field)
            return [
                ShownText(
                    view: field, viewName: name, text: placeholder.string, available: text.size, needed: need, ink: ink, window: window, room: room,
                    alignment: field.alignment, origin: text.origin)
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
                    ink: ink(of: button.attributedTitle, in: title, alignment: .center, view: button), window: window, room: room, alignment: .center,
                    origin: title.origin)
            ]
        }
        if let row = view as? RowTextView {
            return row.shownLines.filter { !$0.text.isEmpty }.map { line in
                let string = NSAttributedString(string: line.text, attributes: [.font: line.style.font])
                return ShownText(
                    view: row, viewName: name, text: line.text, available: line.frame.size, needed: NSSize(width: string.size().width, height: line.frame.height),
                    ink: ink(of: string, in: line.frame, alignment: .natural, view: row), window: window, room: room, alignment: .natural,
                    origin: line.frame.origin, formatted: [.separator, .gutterTime].contains(line.style),
                    sentence: line.style == .summary)
            }
        }
        return []
    }

    /// Where `string`'s glyphs are inked when it is laid out on one line in `rect` of `view` with `alignment`: the
    /// glyphs' own bounds, placed where the alignment starts the line, so a letter's side bearing is no ink. A line
    /// wider than `rect` is cut or truncated inside it, which the width check finds, so its ink is `rect`.
    private static func ink(of string: NSAttributedString, in rect: NSRect, alignment: NSTextAlignment, view: NSView) -> NSRect {
        let line = CTLineCreateWithAttributedString(string)
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        guard advance <= rect.width + tolerance else {
            return rect
        }
        let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let free = rect.width - advance
        let start: CGFloat =
            switch alignment {
            case .center: rect.minX + free / 2
            case .right: rect.minX + free
            case .left: rect.minX
            default: view.userInterfaceLayoutDirection == .rightToLeft ? rect.minX + free : rect.minX
            }
        return NSRect(x: start + glyphs.minX, y: rect.minY, width: glyphs.width, height: rect.height)
    }

    /// The width a one-line field needs for its text to show whole: the text's advance, plus the padding a truncating
    /// field keeps (it cuts the text to "…" once it reaches its padding, `TextFieldPadding`), or, for a clipping field (a
    /// label's default), the padding on the side its alignment starts from, since it draws into its padding and cuts
    /// only at its frame: a centred label shows whole while its text is no wider than its frame. A field whose value
    /// carries its own paragraph style draws as a clipping one whatever its mode: W13.2 drew "Datenschutz & Sicherheit"
    /// whole in fields 0 to 3.5 pt wider than its advance with a truncating style on the value, where the same field
    /// truncated it until 4 pt wider with the mode on the field alone. Its fitting width is no measure of this: AppKit
    /// pads it past what the label draws (W13.2: German's "Erwähnungen" fits 75 pt there and draws whole, 67 pt of ink,
    /// in the rail's 72).
    private static func oneLineWidth(of field: NSTextField) -> CGFloat {
        let value = field.attributedStringValue
        let advance = value.size().width
        let ownStyle = ViewTreeIsland.paragraphStyle(of: value) != nil
        if ownStyle || [.byClipping, .byWordWrapping, .byCharWrapping].contains(field.lineBreakMode) {
            return field.alignment == .center ? advance : advance + TextFieldPadding.horizontal
        }
        return advance + 2 * TextFieldPadding.horizontal
    }

    /// Whether `view`, inside a scroll view, is scrolled out of its clip view: it has a size and none of it shows. A view
    /// without a size was squeezed, not scrolled, and is checked.
    private static func isScrolledOut(_ view: NSView) -> Bool {
        let visible = view.visibleRect
        return view.bounds.width >= collapsed && view.bounds.height >= collapsed && (visible.width <= tolerance || visible.height <= tolerance)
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
    /// Where its glyphs are inked, in window coordinates (bottom-left origin).
    let ink: NSRect
    /// The part of the window the view may draw in, in window coordinates: its bounds, cut by the ancestors that clip
    /// and by the window.
    let room: NSRect
    /// The view's size.
    let size: NSSize
    /// The window's height, which turns window coordinates into the top-left ones of a finding.
    let windowHeight: CGFloat
    /// Whether the locale's formatter wrote it: a date divider's label or a time in the transcript's gutter.
    let formatted: Bool
    /// Whether it is a system row's sentence.
    let sentence: Bool

    /// A text of `view` at `origin` in the view (its bounds' origin when nil), its glyphs inked at `ink` in the view,
    /// which may draw inside `room`.
    init(
        view: NSView, viewName: String, text: String, available: NSSize, needed: NSSize, ink: NSRect, window: NSWindow, room: NSRect,
        alignment: NSTextAlignment, origin: NSPoint? = nil, formatted: Bool = false, sentence: Bool = false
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
        self.ink = view.convert(ink, to: nil)
        self.room = room
        size = view.bounds.size
        windowHeight = height
    }

    /// The finding for this text when it does not fit its view: its view was squeezed to nothing, it is drawn outside
    /// the part of the window its view may draw in, or it needs more width or height than its view gives it.
    var misfit: TextFitFinding? {
        if size.width < TextFitAudit.collapsed || size.height < TextFitAudit.collapsed {
            return TextFitFinding(kind: .collapsed, text: text, view: viewName, frame: inked, wanted: needed.width, formatted: formatted)
        }
        if room.isNull || !room.insetBy(dx: -TextFitAudit.tolerance, dy: -TextFitAudit.tolerance).contains(ink) {
            let shown = room.isNull ? NSRect.zero : NSRect(x: room.minX, y: windowHeight - room.maxY, width: room.width, height: room.height)
            let glyphs = NSRect(x: ink.minX, y: windowHeight - ink.maxY, width: ink.width, height: ink.height)
            return TextFitFinding(kind: .drawnOutside(shown), text: text, view: viewName, frame: glyphs, wanted: needed.width, formatted: formatted)
        }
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
        case .drawnOutside(let room):
            return "\"\(text)\" (\(view)) is drawn \(place), outside where its view shows (\(Int(room.minX)),\(Int(room.minY)) \(Int(room.width))x\(Int(room.height)))"
        case .collapsed: return "\"\(text)\" (\(view)) is in a view squeezed under 1 pt, \(place)"
        }
    }

    /// Whether the text cannot be seen at all, whatever words it holds: drawn outside where its view shows, or in a
    /// view squeezed to nothing. A truncated name is a design's choice; a vanished one never is.
    var hidesText: Bool {
        switch kind {
        case .drawnOutside, .collapsed: true
        case .tooWide, .tooTall, .overlaps: false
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
    /// It is drawn outside the part of the window its view shows (window points, top-left origin; empty when its view
    /// is outside the window or a clipping ancestor altogether).
    case drawnOutside(NSRect)
    /// Its view was squeezed under a point wide or tall.
    case collapsed
}

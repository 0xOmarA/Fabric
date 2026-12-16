import AppKit
import FabricComponents
import CoreText
import FabricTestHarness
import FabricTestViews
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
///   draws its title outside the tab (W13.2's Arabic S1).
/// - The texts inside a field or a button count as any other: a label the field holds (the search field's scope label)
///   and the field editor that draws a focused field's value, measured where it laid its line out. A field being
///   edited draws no value of its own, and AppKit's own title field inside a button (`NSButtonTextField`, showing the
///   button's title) is the button's title, which the button is measured for.
/// - Hosted SwiftUI's texts (`DrawnTextReader`) are held to the window, to the 1 pt minimum and to the overlap rule, by
///   the frames their accessibility elements give. Their width is not measured against what their font needs: an
///   element gives a truncated text's full string and its cut frame, but no font (W13.2 probe, 2026-11-10), so a
///   SwiftUI text truncated or cut by its container inside the window is not found here.
/// - A shown view that has text and was squeezed under a point wide or tall shows none of it (a long neighbour that
///   collapsed it under Auto Layout).
/// - A view is checked while it is shown: not hidden and not transparent. Inside a scroll view, a row scrolled out of
///   its clip view is skipped, and a row scrolled half out of it is scrolling, not clipping, so a clip view's content
///   is not held to the clip view or the window.
/// - Two texts overlap when the frames their text takes (the text's own width inside its view, placed by its
///   alignment; a hosted text's element frame) intersect by more than half a point both ways, a field's value and a
///   label inside the field included (W13.2's Arabic S4 drew "glass" over "example.org"). Texts of one view, and a
///   SwiftUI element and the elements it holds, are one drawing, not two.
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
        return findings + hostedFindings(in: window, root: root, texts: texts)
    }

    /// The hosted SwiftUI texts of `window` (`DrawnTextReader`, a container's label and a field's placeholder left out:
    /// the view walk measures placeholders) that are drawn outside the window, squeezed under a point, or over another
    /// hosted text (one not nested in it) or over one of the view walk's `texts`. A text inside a scroll view's document
    /// (a Settings pane longer than the window) is shown by scrolling, so lying past the window's edge is no finding;
    /// one outside the scroll view's visible width, which scrolling up and down never shows, is.
    private static func hostedFindings(in window: NSWindow, root: NSView, texts: [ShownText]) -> [TextFitFinding] {
        let bounds = NSRect(origin: .zero, size: root.bounds.size)
        let documents = scrollDocuments(in: root)
        let hosted = DrawnTextReader.placedTexts(of: window).filter {
            $0.drawn.role != NSAccessibility.Role.group.rawValue && $0.drawn.role != DrawnTextReader.placeholderRole
        }
        let frames = hosted.map { NSRect(x: $0.drawn.frame.x, y: $0.drawn.frame.y, width: $0.drawn.frame.width, height: $0.drawn.frame.height) }
        var findings: [TextFitFinding] = []
        for (index, placed) in hosted.enumerated() {
            let drawn = placed.drawn
            let frame = frames[index]
            let name = "SwiftUI \(drawn.role)"
            if frame.width < collapsed || frame.height < collapsed {
                findings.append(TextFitFinding(kind: .collapsed, text: drawn.text, view: name, frame: frame, wanted: 0, formatted: false))
                continue
            }
            if let scroll = documents.first(where: { $0.document.intersects(frame) }) {
                // Scrolling shows a text anywhere in the content, but only within the visible width: a pane that scrolls
                // up and down never shows a text cut off at its side.
                let reachable = scroll.document.insetBy(dx: -tolerance, dy: -tolerance).contains(frame)
                    && frame.minX >= scroll.visible.minX - tolerance && frame.maxX <= scroll.visible.maxX + tolerance
                if !reachable {
                    findings.append(
                        TextFitFinding(kind: .drawnOutside(scroll.visible), text: drawn.text, view: name, frame: frame, wanted: frame.width, formatted: false))
                }
            } else if !bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(frame) {
                findings.append(TextFitFinding(kind: .drawnOutside(bounds), text: drawn.text, view: name, frame: frame, wanted: frame.width, formatted: false))
            }
            for other in (index + 1)..<hosted.count where !placed.nests(with: hosted[other]) && crosses(frame, frames[other]) {
                findings.append(
                    TextFitFinding(kind: .overlaps(hosted[other].drawn.text), text: drawn.text, view: name, frame: frame, wanted: frames[other].width, formatted: false))
            }
            for text in texts where crosses(frame, text.inked) {
                findings.append(TextFitFinding(kind: .overlaps(text.text), text: drawn.text, view: name, frame: frame, wanted: text.inked.width, formatted: text.formatted))
            }
        }
        return findings
    }

    /// The scroll views under `root`: each one's document and the part of the window it shows, in the top-left window
    /// points the hosted texts are read in.
    private static func scrollDocuments(in root: NSView) -> [(document: NSRect, visible: NSRect)] {
        var found: [(document: NSRect, visible: NSRect)] = []
        var pending = [root]
        while let view = pending.popLast() {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                found.append((topLeft(document.convert(document.bounds, to: root), in: root), topLeft(scroll.convert(scroll.bounds, to: root), in: root)))
            }
            pending.append(contentsOf: view.subviews)
        }
        return found
    }

    /// `rect`, in `root`'s points, measured from the top left.
    private static func topLeft(_ rect: NSRect, in root: NSView) -> NSRect {
        NSRect(x: rect.minX, y: root.isFlipped ? rect.minY : root.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Whether `first` and `second` intersect by more than the tolerance both ways.
    private static func crosses(_ first: NSRect, _ second: NSRect) -> Bool {
        let shared = first.intersection(second)
        return !shared.isNull && shared.width > tolerance && shared.height > tolerance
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
        let isClip = view is NSClipView
        let clips = view.clipsToBounds || view.layer?.masksToBounds == true
        for subview in view.subviews where !isTitleField(subview, of: view) {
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
        if let editor = view as? NSTextView, editor.isFieldEditor {
            return fieldEditorText(editor, name: name, window: window, room: room)
        }
        if let field = view as? NSTextField, let cell = field.cell, !field.stringValue.isEmpty {
            // While the field is edited its field editor, inside it, draws the value; the field draws none.
            guard field.currentEditor() == nil else {
                return []
            }
            if let search = cell as? NSSearchFieldCell {
                let text = search.searchTextRect(forBounds: field.bounds)
                let value = field.attributedStringValue
                let need = NSSize(width: value.size().width + 2 * TextFieldPadding.horizontal, height: text.height)
                let ink = self.ink(of: value, in: text.insetBy(dx: TextFieldPadding.horizontal, dy: 0), alignment: field.alignment, view: field)
                return [
                    ShownText(
                        view: field, viewName: name, text: field.stringValue, available: text.size, needed: need, ink: ink, window: window, room: room,
                        alignment: field.alignment, origin: text.origin)
                ]
            }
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
                let string = NSAttributedString(string: line.text, attributes: [.font: line.font])
                return ShownText(
                    view: row, viewName: name, text: line.text, available: line.frame.size, needed: NSSize(width: string.size().width, height: line.frame.height),
                    ink: ink(of: string, in: line.frame, alignment: .natural, view: row), window: window, room: room, alignment: .natural,
                    origin: line.frame.origin, formatted: [.separator, .gutterTime].contains(line.style),
                    sentence: line.style == .summary)
            }
        }
        return []
    }

    /// Whether `subview` of `parent` is AppKit's own title field inside a button (`NSButtonTextField`), which draws the
    /// button's title: a text field a button holds that shows the button's title. The button is measured for its title;
    /// the title field is that drawing, not a second text over it.
    private static func isTitleField(_ subview: NSView, of parent: NSView) -> Bool {
        guard let button = parent as? NSButton, let field = subview as? NSTextField else {
            return false
        }
        return !button.title.isEmpty && field.stringValue == button.title
    }

    /// The line a field editor draws: its text where the editor laid it out (the rect it gives an input method for its
    /// characters), its ink the glyphs' own bounds inside that line. It scrolls inside its field, so it is never too
    /// wide; it can still overlap a label the field holds. None while it holds no text or laid none out.
    private static func fieldEditorText(_ editor: NSTextView, name: String, window: NSWindow, room: NSRect) -> [ShownText] {
        let string = editor.string
        guard !string.isEmpty else {
            return []
        }
        let storage = editor.attributedString()
        let screen = ViewTreeIsland.firstLineRect(of: editor, range: NSRange(location: 0, length: (string as NSString).length))
        guard screen.width > 0, screen.height > 0 else {
            return []
        }
        let line = editor.convert(window.convertFromScreen(screen), from: nil)
        let glyphs = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(storage), .useGlyphPathBounds)
        let ink = NSRect(x: line.minX + glyphs.minX, y: line.minY, width: glyphs.width, height: line.height)
        return [
            ShownText(
                view: editor, viewName: name, text: string, available: line.size, needed: line.size, ink: ink, window: window, room: room,
                alignment: .left, origin: line.origin)
        ]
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

    /// Whether `first` and `second` overlap: they are texts of two views, their inked frames intersect by more than the
    /// tolerance both ways, and both scroll with the same scroll view (or with none): a transcript row passing under the
    /// conversation's header is scrolling, not overlapping. A view inside another counts as any other: a label inside a
    /// search field drawn over the field's value is an overlap.
    private static func overlap(_ first: ShownText, _ second: ShownText) -> Bool {
        guard first.view !== second.view, first.view.enclosingScrollView === second.view.enclosingScrollView else {
            return false
        }
        return crosses(first.inked, second.inked)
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

    /// Whether the finding is a blocker whatever words the texts hold (DESIGN.md 5.6: text clipped, overlapping or
    /// illegible): a text that cannot be seen, or two texts drawn over each other. A truncated name can be a design's
    /// choice; a name drawn over a query never is.
    var blocksWhateverTheWords: Bool {
        switch kind {
        case .drawnOutside, .collapsed, .overlaps: true
        case .tooWide, .tooTall: false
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

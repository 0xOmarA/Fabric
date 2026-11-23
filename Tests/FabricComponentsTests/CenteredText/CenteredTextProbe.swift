import AppKit
import CoreText
import FabricComponents
import Testing

/// Reads where a component draws its one line of text, and its insertion point, against the box it sits in, from the
/// component's own pixels (the owner's reports 2, 3, 6, 15 and 16 of 2026-11-22: text and cursor above the middle).
///
/// The component is drawn twice offscreen at 2x, once as it is and once with every text it draws made transparent
/// (`hideText`), so the pixels that differ are exactly the text's ink, whatever fill, edge, icon or halo surrounds it.
/// The sample text is capitals with flat tops and bottoms ("HIEN"), so the ink runs from the baseline to the capital
/// height and its middle is the line's optical middle; the partly covered top and bottom pixel rows give the edges to a
/// fraction of a pixel.
@MainActor
enum CenteredTextProbe {
    /// The sample a specimen shows: capitals only, flat at the baseline and at the capital height.
    static let sample = "HIEN"

    /// Where the ink and the insertion point sit, in points from the top of the drawing.
    struct Reading: CustomStringConvertible {
        /// The box the text belongs in.
        let box: CGRect
        /// The text's ink from its top edge to its bottom edge; nil when nothing differed (no text drawn).
        let ink: ClosedRange<CGFloat>?
        /// The ink's leftmost and rightmost columns.
        let inkColumns: ClosedRange<CGFloat>?
        /// The insertion point's rectangle, for a field that has the keyboard.
        let cursor: CGRect?

        /// The vertical distance from the box's middle to the text's optical middle (positive: the text sits low).
        var textOffset: CGFloat? {
            ink.map { ($0.lowerBound + $0.upperBound) / 2 - box.midY }
        }

        /// The horizontal distance from the box's middle to the ink's middle (positive: the text sits right).
        var horizontalOffset: CGFloat? {
            inkColumns.map { ($0.lowerBound + $0.upperBound) / 2 - box.midX }
        }

        /// The vertical distance from the box's middle to the insertion point's middle.
        var cursorOffset: CGFloat? {
            cursor.map { $0.midY - box.midY }
        }

        /// The reading in one line, for a failure message.
        var description: String {
            let text = textOffset.map { "text \(Self.signed($0)) pt" } ?? "no text drawn"
            let across = horizontalOffset.map { ", across \(Self.signed($0)) pt" } ?? ""
            let caret = cursorOffset.map { ", cursor \(Self.signed($0)) pt" } ?? ""
            let extent = ink.map { " (ink \(Self.plain($0.lowerBound))…\(Self.plain($0.upperBound)) in box \(Self.plain(box.minY))…\(Self.plain(box.maxY)))" } ?? ""
            return text + across + caret + extent
        }

        /// `value` to two places with its sign.
        static func signed(_ value: CGFloat) -> String {
            (value >= 0 ? "+" : "") + plain(value)
        }

        /// `value` to two places.
        static func plain(_ value: CGFloat) -> String {
            "\((value * 100).rounded() / 100)"
        }
    }

    /// Registers Lato from the repository's font folder for this process once, so the specimens draw in the face the
    /// app draws in (the kit does not depend on the module that ships it).
    static let lato: Bool = {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/FabricTextLayout/Resources/Fonts")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "ttf" {
            _ = CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
        return NSFont(name: "Lato-Regular", size: 13) != nil
    }()

    /// Lato at `size` and `weight` (regular, semibold or bold), as the app's fonts are.
    static func lato(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        _ = lato
        let name = switch weight {
        case .bold: "Lato-Bold"
        case .semibold: "Lato-Semibold"
        case .black, .heavy: "Lato-Black"
        default: "Lato-Regular"
        }
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    /// Reads `view` drawn at `size` in `appearance`; `box` names the rectangle the text must sit in the middle of (the
    /// view's bounds when nil, in the view's own coordinates), `field` the field whose insertion point is read with the
    /// keyboard in it, `focused` whether `field` has the keyboard while the view is drawn, and `hide` makes the text
    /// transparent where `hideText` cannot reach it, or `hidden` is the same component built with transparent text (its
    /// field `hiddenField`, given the keyboard as `field` is), for a component that resolves its text colours itself.
    static func read(
        _ view: NSView, size: CGSize, appearance: ComponentGalleryAppearance = .light, box: ((NSView) -> CGRect)? = nil,
        field: NSTextField? = nil, focused: Bool = false, hide: ((NSView) -> Void)? = nil, hidden: NSView? = nil, hiddenField: NSTextField? = nil,
        name: String? = nil, editing: ((NSTextView, NSColor) -> Void)? = nil
    ) throws -> Reading {
        let window = hosting(view, size: size, appearance: appearance)
        defer { release(view, from: window) }
        if focused, let field {
            window.makeFirstResponder(field)
            if let editing, let editor = field.currentEditor() as? NSTextView { editing(editor, .labelColor) }
            Self.placeCaretAtEnd(of: field)
        }
        let shown = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let boxRect = topDown(box?(view) ?? view.bounds, in: view)
        let cursor = field.flatMap { insertionPoint(of: $0, in: view, window: window) }
        if !focused {
            window.makeFirstResponder(nil)
        }
        let blank: NSBitmapImageRep
        if let hidden {
            let other = hosting(hidden, size: size, appearance: appearance)
            defer { release(hidden, from: other) }
            if focused, let hiddenField {
                other.makeFirstResponder(hiddenField)
                if let editing, let editor = hiddenField.currentEditor() as? NSTextView { editing(editor, .clear) }
                Self.placeCaretAtEnd(of: hiddenField)
                // A field editor maps its colours for a dark appearance, a clear one included; its text is cleared outright.
                if let editor = hiddenField.currentEditor() as? NSTextView {
                    editor.usesAdaptiveColorMappingForDarkAppearance = false
                    editor.setTextColor(.clear, range: NSRange(location: 0, length: (editor.string as NSString).length))
                    editor.insertionPointColor = .clear
                }
            }
            blank = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in hidden })
        } else {
            if let hide { hide(view) } else { hideText(in: view) }
            blank = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        }
        let (rows, columns) = try difference(shown, blank)
        if let name {
            try keep(shown, named: name)
        }
        return Reading(box: boxRect, ink: rows, inkColumns: columns, cursor: cursor)
    }

    /// The columns, in points from the view's left, that `view` drawn at `size` paints in `rect` in anything other than
    /// the colour at the middle of `rect`'s leading edge (its fill): an icon and its title together, for a solid area.
    /// Rows within `margin` of the area's top and bottom are left out, where rounded corners clip the fill.
    static func content(of view: NSView, size: CGSize, appearance: ComponentGalleryAppearance, in rect: CGRect, margin: CGFloat = 6) throws -> ClosedRange<CGFloat>? {
        let drawn = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let pixels = try GalleryPixels(drawn)
        let scale = CGFloat(pixels.width) / size.width
        let area = topDown(rect, in: view).insetBy(dx: 0, dy: margin)
        guard area.height > 1, area.width > 2 else { return nil }
        let rows = Int((area.minY * scale).rounded(.up))..<Int((area.maxY * scale).rounded(.down))
        let columns = (Int((area.minX * scale).rounded(.up)) + 1)..<(Int((area.maxX * scale).rounded(.down)) - 1)
        guard let first = columns.first, !rows.isEmpty else { return nil }
        let fill = pixels.channels(x: first, y: Int((area.midY * scale).rounded()))
        var strengths = [CGFloat](repeating: 0, count: pixels.width)
        for x in columns {
            for y in rows {
                strengths[x] = max(strengths[x], pixels.distance(x: x, y: y, to: fill))
            }
        }
        return span(strengths, scale: scale)
    }

    /// Writes a drawing as `<name>.png` into `$FABRIC_CENTERED_TEXT_DIR` when that is set, for a person's eye.
    static func keep(_ bitmap: NSBitmapImageRep, named name: String) throws {
        guard let location = ProcessInfo.processInfo.environment["FABRIC_CENTERED_TEXT_DIR"] else { return }
        let directory = URL(filePath: location, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appending(path: "\(name).png"), options: .atomic)
    }

    /// Puts `field`'s insertion point after what it holds, with nothing selected, as typing leaves it: taking the
    /// keyboard selects all of a field's text, and a selection draws its text in the system's selected-text colour,
    /// whatever ink the field was given (in a dark appearance the clear copy's text then still showed).
    static func placeCaretAtEnd(of field: NSTextField) {
        guard let editor = field.currentEditor() as? NSTextView else { return }
        let end = NSRange(location: (editor.string as NSString).length, length: 0)
        // Setting a selection resets the editor's typing attributes, which typing never does; an insertion point
        // already at the end is left as it is.
        if editor.selectedRange() != end {
            editor.setSelectedRange(end)
        }
    }

    /// An offscreen window holding `view` at `size` in `appearance`, as a window on screen would, so a field editor made
    /// when the field takes the keyboard resolves its colours in that appearance.
    static func hosting(_ view: NSView, size: CGSize, appearance: ComponentGalleryAppearance) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: appearance.appearance)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: CGRect(origin: .zero, size: size))
        window.contentView?.addSubview(view)
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        return window
    }

    /// Takes `view` out of `window` and closes it.
    static func release(_ view: NSView, from window: NSWindow) {
        window.makeFirstResponder(nil)
        view.removeFromSuperview()
        window.close()
    }

    /// `rect` of `view`'s coordinates measured from the top.
    static func topDown(_ rect: CGRect, in view: NSView) -> CGRect {
        view.isFlipped ? rect : CGRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The insertion point of `field` with the keyboard in it at the end of what it holds, top-down in `view`: the
    /// field is given the keyboard in `window` and its field editor asked where it draws the caret.
    static func insertionPoint(of field: NSTextField, in view: NSView, window: NSWindow) -> CGRect? {
        guard field.currentEditor() != nil || window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
            return nil
        }
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.updateInsertionPointStateAndRestartTimer(true)
        editor.layoutSubtreeIfNeeded()
        // The caret AppKit shows is a view of its own inside the editor (`NSTextInsertionIndicator`, macOS 14 and
        // later), whichever text system the editor runs on; its frame is the drawn caret.
        if let indicator = editor.subviews.first(where: { $0 is NSTextInsertionIndicator }), !indicator.isHidden, indicator.frame.height > 0 {
            return topDown(view.convert(indicator.frame, from: editor), in: view)
        }
        var caret = CGRect.null
        if let layout = editor.textLayoutManager, let range = layout.textSelections.first?.textRanges.first {
            layout.ensureLayout(for: layout.documentRange)
            layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
                caret = frame
                return false
            }
        }
        if caret.isNull || caret.height == 0 {
            // An editor on TextKit 1 (the secure field's, the toolbar's token editor): the line its insertion point
            // stands on, as it tells an input method (`CaretIsland`).
            let onScreen = CaretIsland.insertionLine(of: editor)
            if onScreen.height > 0 {
                return topDown(view.convert(window.convertFromScreen(onScreen), from: nil), in: view)
            }
        }
        guard !caret.isNull, caret.height > 0 else {
            return nil
        }
        let origin = editor.textContainerOrigin
        let inEditor = caret.offsetBy(dx: origin.x, dy: origin.y)
        return topDown(view.convert(inEditor, from: editor), in: view)
    }


    /// Makes every text `view` and its descendants draw transparent, keeping each font and so every layout.
    static func hideText(in view: NSView) {
        var pending = [view]
        while let next = pending.popLast() {
            pending += next.subviews
            if let popUp = next as? NSPopUpButton {
                for item in popUp.itemArray {
                    item.attributedTitle = clear(item.attributedTitle ?? NSAttributedString(string: item.title, attributes: [.font: popUp.font ?? .systemFont(ofSize: 13)]))
                }
                popUp.synchronizeTitleAndSelectedItem()
            } else if let button = next as? NSButton {
                button.attributedTitle = clear(button.attributedTitle)
                button.attributedAlternateTitle = clear(button.attributedAlternateTitle)
            } else if let field = next as? NSTextField {
                if !(field is NSSearchField) {
                    field.textColor = .clear
                }
                if let editor = field.currentEditor() as? NSTextView {
                    editor.setTextColor(.clear, range: NSRange(location: 0, length: (editor.string as NSString).length))
                } else if !field.stringValue.isEmpty {
                    field.attributedStringValue = clear(field.attributedStringValue)
                }
                let placeholder = field.placeholderAttributedString
                    ?? field.placeholderString.map { NSAttributedString(string: $0, attributes: [.font: field.font ?? .systemFont(ofSize: 13)]) }
                if let placeholder {
                    field.placeholderAttributedString = clear(placeholder)
                }
            } else if let text = next as? NSTextView {
                text.textColor = .clear
                text.setTextColor(.clear, range: NSRange(location: 0, length: (text.string as NSString).length))
            }
            var layers = next.layer.map { [$0] } ?? []
            while let layer = layers.popLast() {
                layers += layer.sublayers ?? []
                (layer as? CATextLayer)?.foregroundColor = NSColor.clear.cgColor
            }
            next.needsDisplay = true
        }
    }

    /// `text` drawn in a transparent colour.
    static func clear(_ text: NSAttributedString) -> NSAttributedString {
        let drawn = NSMutableAttributedString(attributedString: text)
        drawn.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: 0, length: drawn.length))
        return drawn
    }

    /// The rows and columns where two drawings differ, in points from the top left, with the partly covered edge rows
    /// and columns counted by how much they differ against the strongest row or column.
    static func difference(_ shown: NSBitmapImageRep, _ hidden: NSBitmapImageRep) throws -> (ClosedRange<CGFloat>?, ClosedRange<CGFloat>?) {
        let a = try GalleryPixels(shown)
        let b = try GalleryPixels(hidden)
        let scale = CGFloat(a.width) / shown.size.width
        var rows = [CGFloat](repeating: 0, count: a.height)
        var columns = [CGFloat](repeating: 0, count: a.width)
        for y in 0..<a.height {
            for x in 0..<a.width {
                let d = a.distance(to: b, x: x, y: y)
                rows[y] = max(rows[y], d)
                columns[x] = max(columns[x], d)
            }
        }
        return (span(rows, scale: scale), span(columns, scale: scale))
    }

    /// The extent of the differing pixels along one axis, in points, edge pixels counted by their share of the full
    /// difference; nil when no pixel differs noticeably.
    private static func span(_ strengths: [CGFloat], scale: CGFloat) -> ClosedRange<CGFloat>? {
        let full = strengths.max() ?? 0
        guard full > 0.08 else {
            return nil
        }
        let threshold = full * 0.04
        guard let first = strengths.firstIndex(where: { $0 > threshold }), let last = strengths.lastIndex(where: { $0 > threshold }) else {
            return nil
        }
        let top = CGFloat(first) + 1 - min(strengths[first] / full, 1)
        let bottom = CGFloat(last) + min(strengths[last] / full, 1)
        return (top / scale)...(bottom / scale)
    }
}

extension NSColor {
    /// The largest difference of any channel between this colour and `other`, alpha weighted.
    func distance(to other: NSColor) -> CGFloat {
        let pr = redComponent * alphaComponent, qr = other.redComponent * other.alphaComponent
        let pg = greenComponent * alphaComponent, qg = other.greenComponent * other.alphaComponent
        let pb = blueComponent * alphaComponent, qb = other.blueComponent * other.alphaComponent
        return max(abs(pr - qr), abs(pg - qg), abs(pb - qb), abs(alphaComponent - other.alphaComponent))
    }
}

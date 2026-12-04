package import AppKit
internal import Foundation

/// The in-app driver's `drawn` read: what a view draws, from its layers and properties, never from pixels (no picture of
/// the screen is taken). A row tells from it whether a control draws a state its accessibility value claims, such as
/// the rail's chosen tile (its fill) against its radio button's value.
///
/// The view is the element's own when the element is a view, or the control of a cell. Colours are sRGB components
/// (red, green, blue, alpha, each 0 to 1, rounded to three places), null when the layer has none; frames are in the
/// view's layer coordinates.
@MainActor
package enum SuiteDrawnState {
    /// The JSON object of what `object`'s view draws, nil when no view draws it: the object itself when it is a view,
    /// else the control among `windows`' views whose cell it is (a cell's own `controlView` is an unowned reference the
    /// strict memory checks refuse).
    package static func read(_ object: NSObject, in windows: [NSWindow]) -> [String: Any]? {
        guard let view = (object as? NSView) ?? control(holding: object, in: windows) else {
            return nil
        }
        var line: [String: Any] = [
            "class": String(describing: type(of: view)), "bounds": [Double(view.bounds.width), Double(view.bounds.height)], "hidden": view.isHiddenOrHasHiddenAncestor,
            "background": colour(view.layer?.backgroundColor),
        ]
        if let image = (view as? NSButton)?.image ?? (view as? NSImageView)?.image {
            line["image"] = [Double(image.size.width), Double(image.size.height)]
        }
        // A background window suppresses the blinking indicator. The input method still gets its native screen rect.
        if let editor = view as? NSTextView, editor.selectedRange().length == 0,
            let window = windows.first(where: { $0.firstResponder === editor })
        {
            let rect = editor.unionRectInVisibleSelectedRange
            line["inLiveResize"] = editor.inLiveResize
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            line["insertionFrame"] = [rect.minX, top - rect.maxY, rect.width, rect.height]
            if let clip = editor.enclosingScrollView?.contentView {
                // Sample both rectangles in the same layout pass, including during a live resize.
                let viewport = window.convertToScreen(clip.convert(clip.bounds, to: nil))
                line["viewportFrame"] = [viewport.minX, top - viewport.maxY, viewport.width, viewport.height]
            }
        }
        line["sublayers"] = (view.layer?.sublayers ?? []).map(Self.describe)
        line["views"] = descendants(of: view).map { describeView($0, in: windows) }
        // A table row draws its own look (a message's fill, selection bar and ring) on the row view around the element,
        // which the element's own views never hold: row K14 read only those and missed a chosen message's look.
        if let row = rowView(holding: view, in: windows), row !== view {
            line["row"] = [
                "class": String(describing: type(of: row)), "background": colour(row.layer?.backgroundColor),
                "views": descendants(of: row).map { describeView($0, in: windows) },
            ] as [String: Any]
        }
        if let table = view as? NSTableView { line["selectedRows"] = Array(table.selectedRowIndexes) }
        if let scroll = view.enclosingScrollView {
            let clip = scroll.contentView.bounds
            line["viewport"] = [clip.minX, clip.minY, clip.width, clip.height]
            line["zoom"] = scroll.magnification
        }
        return line
    }

    /// The table row view `view` lies in, searched from the content views of `windows` down through the views that hold
    /// it (a view's own `superview` is an unowned reference the strict memory checks refuse); nil outside any row.
    static func rowView(holding view: NSView, in windows: [NSWindow]) -> NSTableRowView? {
        var pending: [NSView] = windows.compactMap(\.contentView).filter { view.isDescendant(of: $0) }
        while let next = pending.popLast() {
            if let row = next as? NSTableRowView {
                return row
            }
            pending.append(contentsOf: next.subviews.filter { view.isDescendant(of: $0) })
        }
        return nil
    }

    /// The text of every text field among `object`'s view and its descendants, each with the runs drawn with a
    /// background colour (a search result's marks, `SearchMarking`), and of every view that draws its own text and its
    /// marks (`SuiteMarkedText`, a message's matched words): one object per view with its `text` and `marked` runs
    /// (start and length in UTF-16 units, and the run's text); nil when no view draws `object`.
    package static func marks(_ object: NSObject, in windows: [NSWindow]) -> [[String: Any]]? {
        guard let view = (object as? NSView) ?? control(holding: object, in: windows) else {
            return nil
        }
        return ([view] + descendants(of: view)).filter { !$0.isHiddenOrHasHiddenAncestor }.compactMap { shown -> [String: Any]? in
            if let field = shown as? NSTextField {
                let text = field.attributedStringValue
                return ["text": text.string, "marked": markedRuns(of: text)]
            }
            guard let drawn = shown as? any SuiteMarkedText else {
                return nil
            }
            let text = drawn.suiteText as NSString
            let runs: [[String: Any]] = drawn.suiteMarkedRanges.map { range in
                ["start": range.location, "length": range.length, "text": text.substring(with: range)]
            }
            return ["text": drawn.suiteText, "marked": runs]
        }
    }

    /// The runs of `text` drawn with a background colour, each with its start and length in UTF-16 units and its text;
    /// read through `AttributedString`'s runs, whose iteration needs no pointer.
    static func markedRuns(of text: NSAttributedString) -> [[String: Any]] {
        guard let runs = try? AttributedString(text, including: \.appKit) else {
            return []
        }
        return runs.runs.compactMap { run -> [String: Any]? in
            guard run.appKit.backgroundColor != nil else {
                return nil
            }
            let span = NSRange(run.range, in: runs)
            return ["start": span.location, "length": span.length, "text": String(runs[run.range].characters)]
        }
    }

    /// The views under `view`, depth first, at most `limit` of them and `depth` levels down.
    static func descendants(of view: NSView, depth: Int = 8, limit: Int = 400) -> [NSView] {
        var found: [NSView] = []
        var pending: [(NSView, Int)] = view.subviews.reversed().map { ($0, 1) }
        while let (next, level) = pending.popLast(), found.count < limit {
            found.append(next)
            if level < depth {
                pending.append(contentsOf: next.subviews.reversed().map { ($0, level + 1) })
            }
        }
        return found
    }

    /// One view: its class, its frame on the screen from the top left (as Accessibility frames are), whether it is
    /// hidden, its layer's background and border colours.
    static func describeView(_ view: NSView, in windows: [NSWindow]) -> [String: Any] {
        var entry: [String: Any] = [
            "class": String(describing: type(of: view)), "hidden": view.isHiddenOrHasHiddenAncestor,
            "background": colour(view.layer?.backgroundColor), "border": colour(view.layer?.borderColor),
            "borderWidth": Double(view.layer?.borderWidth ?? 0),
        ]
        // The window is found among `windows` (a view's own `window` is an unowned reference the strict memory checks
        // refuse).
        if let window = windows.first(where: { candidate in candidate.contentView.map { view.isDescendant(of: $0) } ?? false }) {
            let screen = window.convertToScreen(view.convert(view.bounds, to: nil))
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            entry["frame"] = [screen.minX, top - screen.maxY, screen.width, screen.height].map(Double.init)
        } else {
            entry["frame"] = NSNull()
        }
        return entry
    }

    /// The control whose cell is `cell`, searched from the content views of `windows` down.
    static func control(holding cell: NSObject, in windows: [NSWindow]) -> NSControl? {
        var pending: [NSView] = windows.compactMap(\.contentView)
        while let view = pending.popLast() {
            if let control = view as? NSControl, control.cell === cell {
                return control
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// One sublayer: class, frame, hidden, background, and a shape layer's fill, stroke and path box.
    static func describe(_ layer: CALayer) -> [String: Any] {
        var entry: [String: Any] = [
            "class": String(describing: type(of: layer)),
            "frame": [layer.frame.minX, layer.frame.minY, layer.frame.width, layer.frame.height].map(Double.init),
            "hidden": layer.isHidden, "background": colour(layer.backgroundColor),
        ]
        if let shape = layer as? CAShapeLayer {
            entry["fill"] = colour(shape.fillColor)
            entry["stroke"] = colour(shape.strokeColor)
            if let path = shape.path {
                let box = path.boundingBox
                entry["path"] = [box.minX, box.minY, box.width, box.height].map(Double.init)
            } else {
                entry["path"] = NSNull()
            }
        }
        return entry
    }

    /// `value` as rounded sRGB components, or null.
    static func colour(_ value: CGColor?) -> Any {
        components(of: value).map { $0 as Any } ?? NSNull()
    }

    /// The rounded sRGB components of `value`, nil without a colour.
    static func components(of value: CGColor?) -> [Double]? {
        value.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }.map { srgb in
            [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent].map { (Double($0) * 1000).rounded() / 1000 }
        }
    }
}

/// A view that draws its text and its marks itself (a message's matched words, drawn behind its glyphs), read by the
/// in-app marks as a text field's background runs are (`SuiteDrawnState.marks`).
@MainActor
package protocol SuiteMarkedText: AnyObject {
    /// The text the view draws.
    var suiteText: String { get }
    /// The ranges of `suiteText` it marks, in UTF-16 units.
    var suiteMarkedRanges: [NSRange] { get }
}

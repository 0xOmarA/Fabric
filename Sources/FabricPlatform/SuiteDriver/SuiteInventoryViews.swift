internal import AppKit
internal import ObjectiveC

/// The in-app driver's `inventory` read: what the first normal-level window draws, as numbers to set against another
/// app's computed styles. It draws the window once into a bitmap, as `picture` does, while it records every string
/// drawn through AppKit's string drawing (`NSAttributedString` and `NSString` `draw…` calls): the text, each run's font
/// (name, size, weight) and colour, and where it landed, mapped through the drawing's transform into window points from
/// the top left. Then it lists every shown view with its class, frame, layer background, corner radius, border and
/// accessibility role and label, and the font and colour of each text field and text view.
///
/// One JSON line per item, `"kind"` "text" or "view". Text drawn by Core Text directly (`CTLineDraw`) is not seen here;
/// such views list their text through their accessibility label.
@MainActor
package enum SuiteInventory {
    /// Draws the first normal-level window and answers its texts and views, one JSON line each.
    /// The window's frame view while an inventory is being taken.
    private static weak var rootView: NSView?

    /// `rect`, in the coordinates of the view drawing now, as a window frame from the top left in points; nil when no
    /// view is drawing or no inventory is being taken.
    static func windowFrame(of rect: CGRect) -> [Double]? {
        guard let root = rootView, let view = NSView.focusView, unsafe view.window === root.window else { return nil }
        let box = view.convert(rect, to: root)
        let top = root.isFlipped ? box.minY : root.bounds.height - box.maxY
        return [Double(box.minX), Double(top), Double(box.width), Double(box.height)]
    }

    static func take(of application: NSApplication) -> SuiteDriverCommands.Answer {
        guard let window = application.orderedWindows.first(where: { $0.isVisible && $0.level == .normal }),
              let root = SuitePicture.frameView(of: window) else {
            return .failed(2, "no windows")
        }
        installReplacements()
        rootView = root
        defer { rootView = nil }
        SuiteTextRecording.start(deviceHeight: root.bounds.height * window.backingScaleFactor, scale: window.backingScaleFactor)
        root.needsDisplay = true
        for view in shownViews(under: root) { view.needsDisplay = true }
        let drawn = SuitePicture.drawing(of: window) != nil
        let texts = SuiteTextRecording.stop()
        guard drawn else {
            return .failed(4, "the window's drawing could not be read back")
        }
        var lines = texts
        for view in shownViews(under: root) {
            lines.append(SuiteDriverCommands.json(describe(view, root: root)))
        }
        return .done(lines.map { $0 + "\n" }.joined())
    }

    // MARK: - Views

    private static func shownViews(under root: NSView) -> [NSView] {
        var found: [NSView] = []
        var stack = [root]
        while let view = stack.popLast() {
            guard !view.isHidden, view.alphaValue > 0.01, !view.bounds.isEmpty else { continue }
            found.append(view)
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }

    private static func hundredths(_ value: CGFloat) -> Double { (Double(value) * 100).rounded() / 100 }

    private static func describe(_ view: NSView, root: NSView) -> [String: Any] {
        let box = view.convert(view.bounds, to: root)
        let top = root.isFlipped ? box.minY : root.bounds.height - box.maxY
        var entry: [String: Any] = [
            "kind": "view", "class": String(describing: type(of: view)),
            "frame": [box.minX, top, box.width, box.height].map(hundredths),
        ]
        if let role = view.accessibilityRole()?.rawValue { entry["role"] = role }
        let label = view.accessibilityLabel() ?? ""
        if !label.isEmpty { entry["label"] = label }
        if view.alphaValue < 1 { entry["alpha"] = Double(view.alphaValue) }
        // Dynamic colours resolve in the view's own appearance; the fields go through a box, not a captured variable.
        let fields = FieldBox()
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            var entry: [String: Any] = [:]
            if let layer = view.layer {
                if let background = layer.backgroundColor { entry["background"] = SuiteDrawnState.colour(background) }
                if layer.cornerRadius > 0 { entry["radius"] = Double(layer.cornerRadius) }
                if layer.borderWidth > 0 {
                    entry["border"] = Double(layer.borderWidth)
                    entry["borderColour"] = SuiteDrawnState.colour(layer.borderColor)
                }
            }
            if let field = view as? NSTextField {
                entry["text"] = field.stringValue
                if let font = field.font { entry.merge(SuiteTextRecording.fontFields(font)) { a, _ in a } }
                if let colour = field.textColor { entry["colour"] = SuiteDrawnState.colour(colour.cgColor) }
            } else if let textView = view as? NSTextView {
                entry["text"] = String(textView.string.prefix(200))
                if let font = textView.font { entry.merge(SuiteTextRecording.fontFields(font)) { a, _ in a } }
                if let colour = textView.textColor { entry["colour"] = SuiteDrawnState.colour(colour.cgColor) }
            } else if let button = view as? NSButton {
                if !button.title.isEmpty { entry["text"] = button.title }
                if let font = button.font { entry.merge(SuiteTextRecording.fontFields(font)) { a, _ in a } }
                if let tint = button.contentTintColor { entry["tint"] = SuiteDrawnState.colour(tint.cgColor) }
            } else if let image = view as? NSImageView {
                if let size = image.image?.size { entry["image"] = [Double(size.width), Double(size.height)] }
                if let tint = image.contentTintColor { entry["tint"] = SuiteDrawnState.colour(tint.cgColor) }
            }
            fields.fields = entry
        }
        entry.merge(fields.fields) { a, _ in a }
        return entry
    }


    // MARK: - Replacements

    private static var installed = false

    private static func installReplacements() {
        guard !installed else { return }
        installed = true
        let pairs: [(any AnyObject.Type, Selector, Selector)] = [
            (NSAttributedString.self, #selector(NSAttributedString.draw(at:)), #selector(NSAttributedString.suiteDraw(at:))),
            (NSAttributedString.self, #selector(NSAttributedString.draw(in:)), #selector(NSAttributedString.suiteDraw(in:))),
            (NSAttributedString.self, #selector(NSAttributedString.draw(with:options:context:)),
             #selector(NSAttributedString.suiteDraw(with:options:context:))),
            (NSString.self, #selector(NSString.draw(at:withAttributes:)), #selector(NSString.suiteDraw(at:withAttributes:))),
            (NSString.self, #selector(NSString.draw(in:withAttributes:)), #selector(NSString.suiteDraw(in:withAttributes:))),
            (NSString.self, #selector(NSString.draw(with:options:attributes:context:)),
             #selector(NSString.suiteDraw(with:options:attributes:context:))),
        ]
        for (owner, original, replacement): (any AnyObject.Type, Selector, Selector) in pairs {
            guard let a = unsafe class_getInstanceMethod(owner, original), let b = unsafe class_getInstanceMethod(owner, replacement) else { continue }
            unsafe method_exchangeImplementations(a, b)
        }
    }
}


package import AppKit
internal import Synchronization

/// Fields gathered inside a drawing-appearance block.
final class FieldBox {
    var fields: [String: Any] = [:]
}

// After the exchange each `suiteDraw…` method runs AppKit's original drawing.
extension NSAttributedString {
    @objc dynamic func suiteDraw(at point: NSPoint) {
        SuiteTextRecording.observe(self, CGRect(origin: point, size: size()), call: "draw(at:)") { suiteDraw(at: point) }
    }

    @objc dynamic func suiteDraw(in rect: NSRect) {
        SuiteTextRecording.observe(self, rect, call: "draw(in:)") { suiteDraw(in: rect) }
    }

    @objc dynamic func suiteDraw(with rect: NSRect, options: NSString.DrawingOptions, context: NSStringDrawingContext?) {
        SuiteTextRecording.observe(self, rect, call: "draw(with:)") { suiteDraw(with: rect, options: options, context: context) }
    }
}

extension NSString {
    @objc dynamic func suiteDraw(at point: NSPoint, withAttributes attributes: [NSAttributedString.Key: Any]?) {
        let text = NSAttributedString(string: self as String, attributes: attributes)
        SuiteTextRecording.observe(text, CGRect(origin: point, size: text.size()), call: "draw(at:)") { suiteDraw(at: point, withAttributes: attributes) }
    }

    @objc dynamic func suiteDraw(in rect: NSRect, withAttributes attributes: [NSAttributedString.Key: Any]?) {
        let text = NSAttributedString(string: self as String, attributes: attributes)
        SuiteTextRecording.observe(text, rect, call: "draw(in:)") { suiteDraw(in: rect, withAttributes: attributes) }
    }

    @objc dynamic func suiteDraw(with rect: NSRect, options: NSString.DrawingOptions, attributes: [NSAttributedString.Key: Any]?,
                                 context: NSStringDrawingContext?) {
        let text = NSAttributedString(string: self as String, attributes: attributes)
        SuiteTextRecording.observe(text, rect, call: "draw(with:)") {
            suiteDraw(with: rect, options: options, attributes: attributes, context: context)
        }
    }
}

/// The strings drawn while an inventory is being taken, as JSON lines; safe to reach from any thread, since AppKit may
/// draw strings off the main thread for things other than the window being read.
package nonisolated enum SuiteTextRecording {
    private struct State {
        var lines: [String]?
        var depth = 0
        var deviceHeight: Double = 0
        var scale: Double = 2
    }

    private static let state = Mutex(State())

    static func start(deviceHeight: CGFloat, scale: CGFloat) {
        state.withLock { $0 = State(lines: [], depth: 0, deviceHeight: Double(deviceHeight), scale: Double(scale)) }
    }

    static func stop() -> [String] {
        state.withLock { current in
            let lines = current.lines ?? []
            current.lines = nil
            return lines
        }
    }

    /// Records `text` (drawn into `rect`, user space of the current context) when it is the outermost string drawing
    /// call of an inventory on the main thread, then draws it with `draw`.
    static func observe(_ text: NSAttributedString, _ rect: CGRect, call: String, draw: () -> Void) {
        let outermost = Thread.isMainThread && state.withLock { current in
            guard current.lines != nil else { return false }
            current.depth += 1
            return current.depth == 1
        }
        if outermost, let line = line(for: text, in: rect, call: call) {
            state.withLock { $0.lines?.append(line) }
        }
        draw()
        if Thread.isMainThread {
            state.withLock { current in
                if current.lines != nil, current.depth > 0 { current.depth -= 1 }
            }
        }
    }

    /// Whether an inventory is being taken now, so a view drawing with Core Text can list its runs.
    package static var isTaking: Bool {
        state.withLock { $0.lines != nil }
    }

    /// Records one run a view draws with Core Text: `rect` in the drawing view's coordinates, `colour` its ink.
    @MainActor
    package static func record(text: String, in rect: CGRect, fontName: String, fontSize: Double, colour: CGColor) {
        guard let frame = SuiteInventory.windowFrame(of: rect) else { return }
        let run: [String: Any] = ["text": text, "font": fontName, "fontSize": fontSize,
                                  "colour": SuiteDrawnState.colour(colour) as Any]
        let entry: [String: Any] = ["kind": "text", "call": "CTLineDraw", "text": text, "frame": frame.map(rounded),
                                    "size": [rounded(Double(rect.width)), rounded(Double(rect.height))], "runs": [run]]
        guard JSONSerialization.isValidJSONObject(entry), let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else {
            return
        }
        let line = String(decoding: data, as: UTF8.self)
        state.withLock { $0.lines?.append(line) }
    }

    private static func line(for text: NSAttributedString, in rect: CGRect, call: String) -> String? {
        guard text.length > 0, let graphics = NSGraphicsContext.current else { return nil }
        let (height, scale) = state.withLock { ($0.deviceHeight, $0.scale) }
        // The view drawing now places the rect in the window; a layer-backed view draws into its own layer, where the
        // context's transform only knows the layer. Without a focus view, the transform is all there is.
        let placed = MainActor.assumeIsolated { SuiteInventory.windowFrame(of: rect) }
        let device = rect.applying(graphics.cgContext.ctm)
        let frame = (placed ?? [Double(device.minX) / scale, (height - Double(device.maxY)) / scale, Double(device.width) / scale,
                                Double(device.height) / scale]).map(rounded)
        let size = text.size()
        var runs: [[String: Any]] = []
        var index = 0
        while index < text.length {
            let (attributes, range) = SuiteDriverIsland.attributes(of: text, at: index)
            var run: [String: Any] = ["text": (text.string as NSString).substring(with: range)]
            if let font = attributes[.font] as? NSFont { run.merge(fontFields(font)) { a, _ in a } }
            if let colour = attributes[.foregroundColor] as? NSColor { run["colour"] = components(colour) }
            if let kern = attributes[.kern] as? Double, kern != 0 { run["kern"] = kern }
            if let style = attributes[.paragraphStyle] as? NSParagraphStyle, style.minimumLineHeight > 0 || style.maximumLineHeight > 0 {
                run["lineHeight"] = [Double(style.minimumLineHeight), Double(style.maximumLineHeight)]
            }
            runs.append(run)
            index = max(NSMaxRange(range), index + 1)
        }
        let entry: [String: Any] = ["kind": "text", "call": call, "text": text.string, "frame": frame,
                                    "size": [rounded(Double(size.width)), rounded(Double(size.height))], "runs": runs]
        guard JSONSerialization.isValidJSONObject(entry), let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func fontFields(_ font: NSFont) -> [String: Any] {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weight = (traits?[.weight] as? Double) ?? 0
        return ["font": font.fontName, "fontSize": Double(font.pointSize), "weight": rounded(weight * 10) / 10]
    }

    /// `colour` as sRGB components rounded to thousandths, or nil when it has no sRGB form.
    static func components(_ colour: NSColor) -> [Double]? {
        colour.usingColorSpace(.sRGB).map { srgb in
            [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent].map { (Double($0) * 1000).rounded() / 1000 }
        }
    }

    private static func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }
}

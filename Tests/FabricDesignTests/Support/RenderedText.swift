import AppKit
import FabricTestHarness
import FabricTestViews
import Foundation

/// The text a render draws outside the views' text runs, read for its sidecar (DESIGN.md 5.4 step 6). A SwiftUI form's
/// views leave no runs in the view walk, so each `Text`, button and heading is read from SwiftUI's own accessibility
/// elements, with its string and its frame; SwiftUI builds those elements only while an assistive client asks for the
/// enhanced interface, which the render process turns on once (`enable`), before any render, so every render of the
/// process reads the same tree. An empty field draws its placeholder, which its runs (its value) do not hold. Nothing is
/// recognised from pixels: the strings are the ones AppKit and SwiftUI laid out.
@MainActor
enum DrawnTextReader {
    /// Whether the enhanced interface was turned on.
    private static var enabled = false

    /// Asks hosted SwiftUI for its accessibility elements, as VoiceOver does, once for the process.
    static func enable() {
        guard !enabled else {
            return
        }
        ViewTreeIsland.enableEnhancedUserInterface()
        enabled = true
    }

    /// The texts every SwiftUI hosting view of `window` draws and the placeholders of its empty fields, in tree order,
    /// with frames in window points from the top left.
    static func texts(of window: NSWindow) -> [SidecarDrawnText] {
        placedTexts(of: window).map(\.drawn)
    }

    /// The strings of `texts(of:)`, for fixtures that compare words only.
    static func strings(of window: NSWindow) -> [String] {
        texts(of: window).map(\.text)
    }

    /// `texts(of:)`, each with where its element sits in its hosting view's element tree (`PlacedDrawnText.path`).
    static func placedTexts(of window: NSWindow) -> [PlacedDrawnText] {
        enable()
        guard let root = FrameView.of(window) else {
            return []
        }
        let height = root.bounds.height
        var texts: [PlacedDrawnText] = []
        var pending = [root]
        var hosts = 0
        var placeholders = 0
        while !pending.isEmpty {
            let view = pending.removeFirst()
            if isHosting(view), !view.isHiddenOrHasHiddenAncestor {
                for (index, child) in (view.accessibilityChildren() ?? []).enumerated() {
                    collect(child, in: window, height: height, path: [hosts, index], into: &texts)
                }
                hosts += 1
            }
            if let field = view as? NSTextField, !field.isHiddenOrHasHiddenAncestor, field.stringValue.isEmpty, field.currentEditor() == nil {
                let placeholder = field.placeholderAttributedString?.string ?? field.placeholderString ?? ""
                if !placeholder.isEmpty {
                    let rect = field.convert(field.cell?.titleRect(forBounds: field.bounds) ?? field.bounds, to: nil)
                    let frame = DesignRect(x: Double(rect.minX), y: Double(height - rect.maxY), width: Double(rect.width), height: Double(rect.height))
                    placeholders += 1
                    texts.append(PlacedDrawnText(drawn: SidecarDrawnText(text: placeholder, role: placeholderRole, frame: frame), path: [-placeholders]))
                }
            }
            pending += view.subviews
        }
        return texts
    }

    /// The role a placeholder is recorded with.
    static let placeholderRole = "placeholder"

    /// The deepest element visited, far beyond any form, so a cycle in an element tree cannot loop.
    private static let depthLimit = 64

    /// Records `element`, at `path` in its hosting view's element tree, when it is one of SwiftUI's own elements with
    /// text, then its children. AppKit's views, cells and elements inside a hosting view are not SwiftUI's: the view walk
    /// records their text runs, and only a view's children are visited (a form's scroll view holds the form's elements),
    /// except a nested hosting view's, which the window's walk reaches by itself.
    private static func collect(_ element: Any, in window: NSWindow, height: CGFloat, path: [Int], into texts: inout [PlacedDrawnText]) {
        guard path.count - 2 < depthLimit, !(element is NSCell), !(element is NSAccessibilityElement) else {
            return
        }
        if let view = element as? NSView {
            guard !isHosting(view), !view.isHiddenOrHasHiddenAncestor else {
                return
            }
            for (index, child) in (view.accessibilityChildren() ?? []).enumerated() {
                collect(child, in: window, height: height, path: path + [index], into: &texts)
            }
            return
        }
        guard let node = element as? NSObject else {
            return
        }
        let role = string(of: node, "accessibilityRole")
        let label = string(of: node, "accessibilityLabel")
        let value = string(of: node, "accessibilityValue")
        let title = string(of: node, "accessibilityTitle")
        let text = role == NSAccessibility.Role.staticText.rawValue ? value ?? label : [label, title, value].compactMap(\.self).first { !$0.isEmpty }
        if let text, !text.isEmpty {
            let inWindow = window.convertFromScreen((answer(of: node, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero)
            let frame = DesignRect(
                x: Double(inWindow.minX), y: Double(height - inWindow.maxY), width: Double(inWindow.width), height: Double(inWindow.height))
            texts.append(PlacedDrawnText(drawn: SidecarDrawnText(text: text, role: role ?? "", frame: frame), path: path))
        }
        for (index, child) in (answer(of: node, "accessibilityChildren") as? [Any] ?? []).enumerated() {
            collect(child, in: window, height: height, path: path + [index], into: &texts)
        }
    }

    /// What `node` answers for the accessibility getter `key`, when it answers it: SwiftUI's elements are private
    /// classes that answer the getters without declaring the protocol, so they are asked by name.
    private static func answer(of node: NSObject, _ key: String) -> Any? {
        node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
    }

    /// The string `node` answers for the accessibility getter `key`.
    private static func string(of node: NSObject, _ key: String) -> String? {
        answer(of: node, key) as? String
    }

    /// Whether `view` is a SwiftUI hosting view (`NSHostingView`, or a subclass of it).
    private static func isHosting(_ view: NSView) -> Bool {
        var type: AnyClass? = Swift.type(of: view)
        while let current = type {
            if String(reflecting: current).hasPrefix("SwiftUI.NSHostingView<") {
                return true
            }
            type = class_getSuperclass(current)
        }
        return false
    }
}

/// A text `DrawnTextReader` read, with where its element sits: the hosting view's number in the window's walk, then the
/// element's index among its parent's children at each level (an empty field's placeholder has a path of its own, one
/// negative number). An element whose path starts with another's is a part of it (a button and the title it holds), so
/// the two describe one drawing, never two texts over each other.
struct PlacedDrawnText {
    /// The text, its role and its frame.
    let drawn: SidecarDrawnText
    /// Where its element sits.
    let path: [Int]

    /// Whether this element and `other` are one inside the other.
    func nests(with other: PlacedDrawnText) -> Bool {
        path.starts(with: other.path) || other.path.starts(with: path)
    }
}

/// What a render drew as text, read from its sidecar alone: each shown view's text runs and the other drawn text (hosted
/// SwiftUI's texts, an empty field's placeholder). Accessibility labels, and the labels a SwiftUI container is given,
/// are left out: a label is not drawn. SwiftUI's strings are its elements' own, so a SwiftUI row that combines its texts
/// under one label is read by that label; a check that must prove the pixels measures the ink in the text's frame. A
/// phrase is found inside one of these by its letters and digits, case kept, so a typographic apostrophe, a line break
/// or a run boundary cannot hide it; the same sidecar always gives the same answer.
enum RenderedText {
    /// Every text `sidecar` draws: each shown view's runs joined, each other drawn text but a container's label.
    static func texts(in sidecar: RenderSidecar) -> [String] {
        sidecar.views.filter { $0.visibility == .shown }.map { $0.textRuns.map(\.text).joined() }.filter { !$0.isEmpty }
            + drawnOther(in: sidecar).map(\.text)
    }

    /// The texts outside the runs that `sidecar` draws: every one but a SwiftUI container's (`AXGroup`) label.
    static func drawnOther(in sidecar: RenderSidecar) -> [SidecarDrawnText] {
        sidecar.drawnText.filter { $0.role != NSAccessibility.Role.group.rawValue }
    }

    /// Whether `phrase` is drawn in `sidecar`.
    static func contains(_ phrase: String, in sidecar: RenderSidecar) -> Bool {
        contains(phrase, in: texts(in: sidecar))
    }

    /// Whether `phrase` is inside one of `texts`, compared by letters and digits alone.
    static func contains(_ phrase: String, in texts: [String]) -> Bool {
        let wanted = letters(of: phrase)
        return !wanted.isEmpty && texts.contains { letters(of: $0).contains(wanted) }
    }

    /// The drawn texts of `sidecar` outside the runs with role `role` (`AXButton`) whose text is exactly `text`.
    static func hosted(_ text: String, role: String, in sidecar: RenderSidecar) -> [SidecarDrawnText] {
        sidecar.drawnText.filter { $0.role == role && $0.text == text }
    }

    /// Where `sidecar` draws `phrase` as text: the frame of each shown view whose runs hold it (the runs' bounds) and of
    /// each other drawn text that holds it. Accessibility labels are left out, since a label is not drawn.
    static func frames(of phrase: String, in sidecar: RenderSidecar) -> [DesignRect] {
        let viewFrames = sidecar.views.filter { $0.visibility == .shown && contains(phrase, in: [$0.textRuns.map(\.text).joined()]) }.compactMap { view in
            view.textRuns.map(\.frame).reduce(nil) { (bounds: DesignRect?, frame) in bounds.map { union($0, frame) } ?? frame }
        }
        return viewFrames + drawnOther(in: sidecar).filter { contains(phrase, in: [$0.text]) }.map(\.frame)
    }

    /// The frames of the buttons `sidecar` draws titled exactly `title`: AppKit controls whose runs read it and hosted
    /// SwiftUI buttons whose element reads it.
    static func buttons(titled title: String, in sidecar: RenderSidecar) -> [DesignRect] {
        let controls = sidecar.views.filter { $0.visibility == .shown && $0.control != .notAControl && $0.textRuns.map(\.text).joined() == title }
        return controls.map(\.frame) + hosted(title, role: NSAccessibility.Role.button.rawValue, in: sidecar).map(\.frame)
    }

    /// The smallest rectangle holding `first` and `second`.
    private static func union(_ first: DesignRect, _ second: DesignRect) -> DesignRect {
        let x = min(first.x, second.x)
        let y = min(first.y, second.y)
        return DesignRect(x: x, y: y, width: max(first.maxX, second.maxX) - x, height: max(first.maxY, second.maxY) - y)
    }

    /// The letters and digits of `text`, everything else dropped.
    static func letters(of text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}

/// Whether a render inks the place a text was laid out: the pixels inside a text's frame hold more than one colour, so
/// the text the sidecar names was drawn there and not left blank.
enum InkMeasure {
    /// The bounds, in points, of the columns inside `band` that hold ink: pixels whose colour moved by more than 1/16 in
    /// any channel from the band's first pixel, its background; `nil` when the band holds none.
    static func span(in band: DesignRect, of pixels: RenderPixels) -> DesignRect? {
        let scale = Double(pixels.scale)
        let top = max(0, Int(band.y * scale))
        let bottom = min(pixels.height, Int(band.maxY * scale))
        let left = max(0, Int(band.x * scale))
        let right = min(pixels.width, Int(band.maxX * scale))
        guard top < bottom, left < right, let background = pixels.colour(x: left, y: top) else {
            return nil
        }
        var first: Int?
        var last: Int?
        for x in left..<right {
            let inked = (top..<bottom).contains { y in
                guard let colour = pixels.colour(x: x, y: y) else {
                    return false
                }
                return abs(colour.red - background.red) > 1.0 / 16 || abs(colour.green - background.green) > 1.0 / 16 || abs(colour.blue - background.blue) > 1.0 / 16
            }
            if inked {
                first = first ?? x
                last = x
            }
        }
        guard let first, let last else {
            return nil
        }
        return DesignRect(x: Double(first) / scale, y: band.y, width: Double(last - first + 1) / scale, height: band.height)
    }

    /// The distinct colours inside `frame` of `pixels`, at 5 bits per channel, sampled at every pixel.
    static func colours(in frame: DesignRect, of pixels: RenderPixels) -> Int {
        let scale = Double(pixels.scale)
        var seen = Set<Int>()
        for y in max(0, Int(frame.y * scale))..<max(0, min(pixels.height, Int(frame.maxY * scale))) {
            for x in max(0, Int(frame.x * scale))..<max(0, min(pixels.width, Int(frame.maxX * scale))) {
                if let colour = pixels.colour(x: x, y: y) {
                    seen.insert((Int(colour.red * 31) << 10) | (Int(colour.green * 31) << 5) | Int(colour.blue * 31))
                }
            }
        }
        return seen.count
    }
}

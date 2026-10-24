package import AppKit

/// The sidecar JSON beside a gallery render (DESIGN.md 5.4 step 6): the sheet's size, appearance, display options and
/// scale, and for every cell its state and frame and every view in it with its class, frame, visibility, alpha, glass,
/// layer colours in sRGB (and the colours a view draws itself, with their roles), text runs, accessibility role and
/// label, and for bubbles the tail, selection, waiting state and fill stops.
nonisolated package struct GallerySidecar: Sendable, Codable, Equatable {
    /// The sheet's name.
    package let sheet: String
    /// The appearance.
    package let appearance: String
    /// The display options.
    package let options: Options
    /// The backing scale of the PNG.
    package let scale: Int
    /// The sheet's size in points.
    package let size: Size
    /// The cells, in drawing order.
    package let cells: [Cell]

    /// The display options as words.
    package struct Options: Sendable, Codable, Equatable {
        /// Reduce Transparency.
        package let transparency: String
        /// Increase Contrast.
        package let contrast: String
        /// Reduce Motion.
        package let motion: String
        /// Differentiate Without Color.
        package let differentiation: String

        /// The words for `options`.
        package init(_ options: DisplayOptions) {
            transparency = "\(options.transparency)"
            contrast = "\(options.contrast)"
            motion = "\(options.motion)"
            differentiation = "\(options.differentiation)"
        }
    }

    /// A size in points.
    package struct Size: Sendable, Codable, Equatable {
        /// The width.
        package let width: Double
        /// The height.
        package let height: Double

        /// The size of `size`.
        package init(_ size: CGSize) {
            width = Double(size.width)
            height = Double(size.height)
        }
    }

    /// A frame in the sheet's coordinates (y down).
    package struct Frame: Sendable, Codable, Equatable {
        /// The left edge.
        package let x: Double
        /// The top edge.
        package let y: Double
        /// The width.
        package let width: Double
        /// The height.
        package let height: Double

        /// The frame of `rect`.
        package init(_ rect: CGRect) {
            x = Double(rect.minX)
            y = Double(rect.minY)
            width = Double(rect.width)
            height = Double(rect.height)
        }
    }

    /// One state of the sheet.
    package struct Cell: Sendable, Codable, Equatable {
        /// The state's name.
        package let state: String
        /// The cell's frame, caption included.
        package let frame: Frame
        /// The views drawing the state.
        package let views: [View]
    }

    /// One view of a cell.
    package struct View: Sendable, Codable, Equatable {
        /// The view's class.
        package let className: String
        /// The frame in the sheet.
        package let frame: Frame
        /// Whether the view or an ancestor is hidden.
        package let hidden: Bool
        /// The view's alpha.
        package let alpha: Double
        /// The glass style when the view is an `NSGlassEffectView`.
        package let glass: String?
        /// Colours of the view's layers, `RRGGBBAA` in sRGB, each with the layer property it fills.
        package let colours: [String]
        /// The text the view shows.
        package let text: TextRun?
        /// The accessibility role.
        package let accessibilityRole: String?
        /// The accessibility label.
        package let accessibilityLabel: String?
        /// For a bubble: its tail and its fill stops (top first).
        package let bubble: Bubble?
    }

    /// A text run.
    package struct TextRun: Sendable, Codable, Equatable {
        /// The string.
        package let string: String
        /// The font's name.
        package let font: String
        /// The size in points.
        package let size: Double
        /// The colour, `RRGGBBAA` in sRGB.
        package let colour: String
    }

    /// A bubble's drawn state.
    package struct Bubble: Sendable, Codable, Equatable {
        /// The side.
        package let side: String
        /// The tail.
        package let tail: String
        /// Whether it is selected or pressed (`bubbleSelected`).
        package let selection: String
        /// Whether it is waiting (`bubblePending`); the view's `alpha` gives the opacity the waiting state applies.
        package let waiting: String
        /// The fill stops, top first, `RRGGBBAA` in sRGB.
        package let fillStops: [String]
        /// Whether the edge stroke shows.
        package let edge: Bool
    }

    /// Every view in `view`'s tree, `view` included, framed in `root`.
    @MainActor
    package static func views(in view: NSView, root: NSView, appearance: DesignAppearance) -> [View] {
        var found: [View] = []
        collect(view, root: root, appearance: appearance, into: &found)
        return found
    }

    /// Adds `view` and its subviews to `found`.
    @MainActor
    private static func collect(_ view: NSView, root: NSView, appearance: DesignAppearance, into found: inout [View]) {
        let layers = view.layer.map { [$0] + ($0.sublayers ?? []) } ?? []
        let bubble = layers.lazy.compactMap { $0 as? BubbleLayer }.first.flatMap { layer -> Bubble? in
            guard let style = layer.appliedStyle else {
                return nil
            }
            return Bubble(
                side: "\(style.side)", tail: "\(style.tail)", selection: "\(style.selection)", waiting: "\(style.waiting)",
                fillStops: layer.fillStops.map { hex($0) }, edge: !layer.edge.isHidden)
        }
        found.append(
            View(
                className: String(describing: type(of: view)), frame: Frame(view.convert(view.bounds, to: root)),
                hidden: view.isHiddenOrHasHiddenAncestor, alpha: Double(view.alphaValue),
                glass: (view as? NSGlassEffectView).map { "\($0.style)" },
                colours: layers.flatMap { colours(of: $0, appearance: appearance) } + drawnColours(of: view, appearance: appearance),
                text: textRun(of: view, appearance: appearance), accessibilityRole: view.accessibilityRole()?.rawValue,
                accessibilityLabel: view.accessibilityLabel(), bubble: bubble))
        for subview in view.subviews {
            collect(subview, root: root, appearance: appearance, into: &found)
        }
    }

    /// The colours a layer fills or strokes with, each named by its property.
    @MainActor
    private static func colours(of layer: CALayer, appearance: DesignAppearance) -> [String] {
        var named: [String] = []
        if let background = layer.backgroundColor.flatMap(hex) {
            named.append("background " + background)
        }
        if layer.borderWidth > 0, let border = layer.borderColor.flatMap(hex) {
            named.append("border " + border)
        }
        if let shape = layer as? CAShapeLayer, !shape.isHidden {
            if let fill = shape.fillColor.flatMap(hex) {
                named.append("fill " + fill)
            }
            if let stroke = shape.strokeColor.flatMap(hex) {
                named.append("stroke " + stroke)
            }
        }
        return named
    }

    /// The colours a view paints in `draw(_:)` rather than through its layers, each with the property and the role
    /// that produced it ("fill searchFlash FFFF0073").
    @MainActor
    private static func drawnColours(of view: NSView, appearance: DesignAppearance) -> [String] {
        guard let source = view as? any GalleryDrawnColours else {
            return []
        }
        return source.drawnColours.map { drawn in
            "\(drawn.property) \(drawn.role.rawValue) " + hex(FabricColor.resolved(drawn.role, in: appearance))
        }
    }

    /// The text of a text field.
    @MainActor
    private static func textRun(of view: NSView, appearance: DesignAppearance) -> TextRun? {
        guard let field = view as? NSTextField, let font = field.font else {
            return nil
        }
        let colour = FabricColor.components(of: field.textColor ?? FabricColor.color(.label), in: appearance)
        return TextRun(string: field.stringValue, font: font.fontName, size: Double(font.pointSize), colour: hex(colour))
    }

    /// `RRGGBBAA` of a colour, or nothing when it has no sRGB form (a pattern).
    private static func hex(_ colour: CGColor) -> String? {
        guard let srgb = colour.converted(to: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil),
            let parts = srgb.components, parts.count >= 4
        else {
            return nil
        }
        return hex(SRGBValue(red: parts[0], green: parts[1], blue: parts[2], alpha: parts[3]))
    }

    /// `RRGGBBAA` of a value.
    private static func hex(_ value: SRGBValue) -> String {
        let alpha = UInt32(max(0, min(255, (value.alpha * 255).rounded())))
        let rgb = String(value.hex, radix: 16, uppercase: true)
        let alphaHex = String(alpha, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 6 &- rgb.count)) + rgb + String(repeating: "0", count: max(0, 2 &- alphaHex.count)) + alphaHex
    }
}

/// A gallery view that paints colour roles in `draw(_:)`, where the sidecar cannot read them from layers, and names
/// them for it (DESIGN.md 5.4 step 6: resolved colours with the role that produced them).
@MainActor
package protocol GalleryDrawnColours {
    /// The roles the view paints, each with the property it paints.
    var drawnColours: [GalleryDrawnColour] { get }
}

/// One colour a view paints: what it paints with it and the role.
nonisolated package struct GalleryDrawnColour: Sendable, Hashable {
    /// What the colour paints.
    package let property: GalleryPaintedProperty
    /// The role resolved.
    package let role: ColourRole
}

/// What a drawn colour paints.
nonisolated package enum GalleryPaintedProperty: String, Sendable, Hashable {
    /// An area's fill.
    case fill
    /// An outline.
    case stroke
}

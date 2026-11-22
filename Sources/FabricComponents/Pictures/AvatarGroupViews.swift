public import AppKit

/// A pair of diagonally stacked faces or a row of people overlapping from the leading end (C28 and C35).
open class PortraitPileView: NSView {
    /// The share of a square each member of the diagonal stack occupies.
    package static let memberShare: CGFloat = 0.67
    /// The maximum number of faces in a horizontal pile.
    package static let maximum = 3
    /// How far adjacent faces overlap in the horizontal pile.
    package static let overlap: CGFloat = 5

    /// Places two members in a square with the trailing one on top.
    package init(first: AvatarFace, second: AvatarFace, side: CGFloat, cutOut: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        first.frame.origin = CGPoint(x: 0, y: side - first.side)
        second.frame.origin = CGPoint(x: side - second.side, y: 0)
        addSubview(first)
        addSubview(second)
        clearOverlap(on: first, below: second, cut: cutOut)
        setAccessibilityElement(false)
    }

    /// Places a short row of people with the leading one on top.
    package init(faces: [AvatarFace], side: CGFloat, cutOutWidth: (CGFloat) -> CGFloat) {
        let visibleFaces = faces.prefix(Self.maximum)
        let step = side - Self.overlap
        let width = side + CGFloat(max(0, visibleFaces.count - 1)) * step
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: side))
        for (index, face) in visibleFaces.enumerated().reversed() {
            face.frame.origin = CGPoint(x: CGFloat(index) * step, y: 0)
            addSubview(face)
        }
        for (above, below) in zip(visibleFaces, visibleFaces.dropFirst()) {
            clearOverlap(on: below, below: above, cut: cutOutWidth(below.side))
        }
        setAccessibilityElement(false)
    }

    /// Portrait piles are built in code.
    public required init?(coder: NSCoder) { nil }

    /// Masks an overlapping outline out of the portrait that lies underneath it.
    private func clearOverlap(on lower: AvatarFace, below upper: AvatarFace, cut: CGFloat) {
        let hole = upper.frame.offsetBy(dx: -lower.frame.minX, dy: -lower.frame.minY).insetBy(dx: -cut, dy: -cut)
        let mask = CAShapeLayer()
        let path = CGMutablePath()
        path.addRect(lower.bounds.insetBy(dx: -bounds.width, dy: -bounds.height))
        path.addPath(ComponentShapes.roundedRect(hole, radius: upper.cornerRadius + cut))
        mask.path = path
        mask.fillRule = .evenOdd
        lower.layer?.mask = mask
    }
}

/// The compact count tile for the number of other people in a conversation (C28).
open class AvatarCountTile: NSView {
    /// The fill, edge and digits for one sidebar appearance.
    package struct Palette {
        /// The tile's fill.
        let fill: NSColor
        /// The colour of its inside edge.
        let edge: NSColor
        /// The digits' text colour.
        let ink: NSColor

        /// Gives the component the list pane's resolved colours.
        package init(fill: NSColor, edge: NSColor, ink: NSColor) {
            self.fill = fill
            self.edge = edge
            self.ink = ink
        }
    }

    /// The number the tile represents.
    package private(set) var count: Int
    /// The centred digits.
    package let label = NSTextField(labelWithString: "")
    /// The continuous inside edge.
    private let edge = ComponentInsideEdgeLayer()
    /// Resolves the list pane's palette when the appearance changes.
    private let palette: (NSAppearance) -> Palette
    /// The compact count tile's border width.
    private static let edgeWidth: CGFloat = 1

    /// Gives the tile its measured size, tabular type and colours.
    package init(count: Int, side: CGFloat, font: NSFont, palette: @escaping (NSAppearance) -> Palette) {
        self.count = count
        self.palette = palette
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.cornerRadius = PersonPictureTokens.radius(side: side)
        layer?.cornerCurve = .continuous
        layer?.addSublayer(edge)
        label.font = font
        label.alignment = .center
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        addSubview(label)
        setAccessibilityElement(false)
        update(count: count)
    }

    /// Count tiles are built in code.
    public required init?(coder: NSCoder) { nil }

    /// Above nine the compact tile uses a bounded label.
    package static func text(for count: Int) -> String {
        count > 9 ? "9+" : String(count)
    }

    /// Reuses this tile for the current count.
    package func update(count: Int) {
        self.count = count
        label.stringValue = Self.text(for: count)
        needsLayout = true
    }

    /// Centres the label and lays out the edge at the measured size.
    override public func layout() {
        super.layout()
        label.sizeToFit()
        label.frame.origin = CGPoint(x: (bounds.width - label.frame.width) / 2, y: (bounds.height - label.frame.height) / 2)
        applyColours()
    }

    /// Applies the correct list pane colours after an appearance change.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Resolves the fill, the inset stroke and the digits together.
    private func applyColours() {
        let colours = palette(effectiveAppearance)
        layer?.backgroundColor = colours.fill.cgColor
        edge.placeEdge(
            in: bounds, radius: PersonPictureTokens.radius(side: bounds.width), width: Self.edgeWidth, colour: colours.edge.cgColor)
        label.textColor = colours.ink
    }
}

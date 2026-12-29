public import AppKit

/// The measured capsule, label and image of a transient C70 confirmation.
open class AppKitToastView: ProgrammaticView {
    /// The native glass placement and its opaque replacement during Reduce Transparency.
    package enum Material {
        /// The title bar is already a continuous background.
        case inline
        /// Lets AppKit draw the glass surround.
        case glass
        /// Uses a solid fill and a measured inside edge.
        case opaque(palette: (NSAppearance) -> (fill: NSColor, edge: NSColor))
    }

    /// The capsule's measured height.
    package static let height: CGFloat = 28
    /// Side clearance from the outline to the content.
    package static let padding: CGFloat = 12
    /// The size of the symbol's slot.
    private static let iconSide: CGFloat = 16
    /// Between the symbol slot and its label.
    private static let iconGap: CGFloat = 6

    /// The glass or opaque capsule.
    package let capsule: NSView
    /// The supplied symbol, painted with the current label ink.
    package let symbol = NSImageView()
    package let label: NSTextField
    /// Opaque capsules resolve an edge and a fill in the effective appearance.
    private let material: Material
    /// The shared inside edge for the opaque alternative.
    private let edge: ComponentInsideEdgeLayer?

    /// Fits a toast from the supplied text, symbol, font and material.
    package init(text: String, font: NSFont, image: NSImage?, ink: NSColor, material: Material, initialAppearance: NSAppearance) {
        self.material = material
        label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = ink
        symbol.image = image
        symbol.contentTintColor = ink
        switch material {
        case .inline:
            edge = nil
            capsule = NSView()
        case .glass:
            edge = nil
            let glass = NSGlassEffectView()
            glass.cornerRadius = Self.height / 2
            capsule = glass
        case .opaque:
            edge = ComponentInsideEdgeLayer()
            let opaque = NSView()
            opaque.wantsLayer = true
            opaque.layer?.cornerRadius = Self.height / 2
            capsule = opaque
        }
        label.sizeToFit()
        let width = (Self.padding * 2 + Self.iconSide + Self.iconGap + label.frame.width).rounded(.up)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: Self.height))
        capsule.frame = bounds
        if let edge {
            capsule.layer?.addSublayer(edge)
        }
        applyColours(in: initialAppearance)
        addSubview(capsule)
        let content = NSView(frame: bounds)
        symbol.frame = CGRect(x: Self.padding, y: (Self.height - Self.iconSide) / 2, width: Self.iconSide, height: Self.iconSide)
        label.frame.origin = CGPoint(x: Self.padding + Self.iconSide + Self.iconGap, y: ((Self.height - label.frame.height) / 2).rounded())
        content.addSubview(symbol)
        content.addSubview(label)
        if let glass = capsule as? NSGlassEffectView {
            glass.contentView = content
        } else {
            capsule.addSubview(content)
        }
        setAccessibilityElement(false)
    }

    /// Keeps the colours of the opaque toast current.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours(in: effectiveAppearance)
    }

    /// Applies the opaque fill and inside edge in the supplied appearance.
    private func applyColours(in appearance: NSAppearance) {
        guard case .opaque(let palette) = material else { return }
        let colours = palette(appearance)
        capsule.layer?.backgroundColor = colours.fill.cgColor
        edge?.placeEdge(in: capsule.bounds, radius: Self.height / 2, width: 1, colour: colours.edge.cgColor)
    }

    /// Transient confirmations never become keyboard stops.
    override public var acceptsFirstResponder: Bool { false }
}

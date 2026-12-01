package import AppKit

/// The field outline distinguishes pointer focus from keyboard navigation (DESIGN 3.11.3).
nonisolated package enum ComposerFieldFocus: Equatable, CaseIterable, Sendable {
    /// The native editor has no focus.
    case resting
    /// The editor received focus by a click or programmatically.
    case editing
    /// The editor received focus by keyboard navigation.
    case keyboard
}

/// Installs and places the glass, field body, and focus treatment around the caller's native editor and accessories.
package final class ComposerFieldChrome {
    /// The single glass container attached to the composer host.
    package let container = NSGlassEffectContainerView()
    /// The interactive material within the container.
    package let glass = NSGlassEffectView()
    /// The backing plate inside the glass.
    package let body: ComposerFieldPlate
    /// The inside outline above the field's controls.
    package let edge: ComposerFieldEdge
    /// The outside halo that marks keyboard focus.
    package let halo: ComposerFocusRingView

    /// Keeps the field background clickable even when accessories pass a hit through.
    private let content = ComposerBoxContentView()

    /// Builds the field chrome around a palette resolved in the current drawing appearance.
    package init(
        body: @escaping () -> NSColor, outline: @escaping @MainActor (ComposerFieldFocus) -> NSColor, halo: @escaping () -> NSColor
    ) {
        self.body = ComposerFieldPlate(colour: body)
        edge = ComposerFieldEdge(colour: outline)
        self.halo = ComposerFocusRingView(colour: halo)
        self.halo.isHidden = true

        container.spacing = ComposerFieldMetrics.glassSpacing
        let containerContent = ComposerGlassContentView()
        containerContent.addSubview(glass)
        container.contentView = containerContent
        glass.cornerRadius = ComposerFieldMetrics.radius
        glass.style = .regular
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        glass.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer")
        self.body.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-body")
        // A band at the top of the field meets the same corners as its glass and outline.
        content.wantsLayer = true
        content.layer?.cornerRadius = ComposerFieldMetrics.radius
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        glass.contentView = content
        content.addSubview(self.body)
    }

    /// Attaches the field and its halo to a top-left host. A click on unused chrome focuses the caller's editor.
    package func install(
        in host: NSView, accessories: [NSView], acceptsBackgroundHit: @escaping (NSView) -> Bool, clicked: @escaping () -> Void
    ) {
        content.acceptsBackgroundHit = acceptsBackgroundHit
        content.clicked = clicked
        for accessory in accessories {
            content.addSubview(accessory)
        }
        content.addSubview(edge)
        host.addSubview(container)
        host.addSubview(halo)
    }

    /// Adds the app's current replacement bar while keeping the same field geometry and glass.
    package func mountReplacement(_ bar: NSView) {
        if !content.subviews.contains(where: { $0 === bar }) {
            content.addSubview(bar)
        }
    }

    /// Sizes the inside and outside decoration to the same field bounds.
    package func place(in frame: CGRect, focus: ComposerFieldFocus) {
        container.frame = frame
        let inside = CGRect(origin: .zero, size: frame.size)
        glass.frame = inside
        body.frame = inside
        edge.frame = inside
        edge.focus = focus
        let haloWidth = ComposerFieldMetrics.halo
        halo.frame = frame.insetBy(dx: -haloWidth, dy: -haloWidth)
        halo.isHidden = focus != .keyboard
    }
}

/// The backing plate of the main field has its measured radius and no independent border.
package final class ComposerFieldPlate: ComposerSurfacePlate {
    /// Creates the backing plate in the caller's theme.
    package init(colour: @escaping () -> NSColor) {
        super.init(radius: ComposerFieldMetrics.radius) { (colour(), nil) }
    }

    /// Plate parts are installed in code.
    package required init?(coder: NSCoder) { nil }
}

/// An inside outline that leaves mouse hits and native editing to the field beneath it.
package final class ComposerFieldEdge: ComposerSurfacePlate {
    /// The latest focus input from the native editor.
    package var focus: ComposerFieldFocus = .resting {
        didSet {
            if focus != oldValue { needsDisplay = true }
        }
    }

    /// The outline colour for the current placement and focus.
    private let colour: @MainActor (ComposerFieldFocus) -> NSColor

    /// Creates a resting outline with the caller's role colours.
    package init(colour: @escaping @MainActor (ComposerFieldFocus) -> NSColor) {
        self.colour = colour
        super.init(radius: ComposerFieldMetrics.radius) { (nil, nil) }
        colours = { [weak self] in
            (nil, self.map { $0.colour($0.focus) })
        }
    }

    /// The field edge is installed in code.
    package required init?(coder: NSCoder) { nil }

    /// The outline never blocks its editor.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The halo outside the message box. It draws over the host without intercepting clicks.
package final class ComposerFocusRingView: NSView {
    /// The focus halo colour in this view's appearance.
    private let colour: () -> NSColor

    /// An outside ring using the field's focus colour.
    package init(colour: @escaping () -> NSColor) {
        self.colour = colour
        super.init(frame: .zero)
    }

    /// The halo is installed in code.
    package required init?(coder: NSCoder) { nil }

    /// Clicks pass to the box.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Resolves the halo again when its appearance changes.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The stroke lies outside the field, with its inner edge against the outline.
    override package func draw(_ dirtyRect: NSRect) {
        let width = ComposerFieldMetrics.halo
        let radius = ComposerFieldMetrics.radius + width / 2
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
        outline.lineWidth = width
        colour().setStroke()
        outline.stroke()
    }
}

/// Uses top-left coordinates for the material inside the glass container.
private final class ComposerGlassContentView: NSView {
    /// Aligns the glass with the composer's flipped host.
    override var isFlipped: Bool { true }
}

/// The field's unused area brings the native editor into focus.
package final class ComposerBoxContentView: NSView {
    /// The placements whose unused background counts as a click into the field.
    package var acceptsBackgroundHit: (NSView) -> Bool = { _ in false }
    /// The editor focus operation.
    package var clicked: () -> Void = {}

    /// Accessories are placed from the top-left.
    override package var isFlipped: Bool { true }

    /// Forward only background hits to the editor and leave controls to their native routes.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is ComposerFieldPlate || acceptsBackgroundHit(hit) ? self : hit
    }

    /// Puts the native editor into focus.
    override package func mouseDown(with event: NSEvent) { clicked() }

    /// The first click into an inactive window also puts the editor into focus.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// A single line of placeholder text over the native editor. It takes no mouse hits or VoiceOver focus.
package final class ComposerPlaceholderLabel: NSTextField {
    /// Makes an empty, drawing-only overlay. The native editor exposes the accessible placeholder.
    package static func overlay() -> ComposerPlaceholderLabel {
        let label = ComposerPlaceholderLabel(labelWithString: "")
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        return label
    }

    /// Hides for typed or marked text, an empty first paragraph with a block, and a replacement bar.
    package func show(isEmpty: Bool, startsWithBlock: Bool, isReplaced: Bool) {
        isHidden = !isEmpty || startsWithBlock || isReplaced
    }

    /// Aligns the placeholder's ink with the native text container.
    package func place(over editor: CGRect, lineHeight: CGFloat = ComposerFieldMetrics.lineHeight) {
        let inset = ComposerFieldMetrics.placeholderInset
        frame = CGRect(x: editor.minX - inset, y: editor.minY, width: editor.width + 2 * inset, height: min(editor.height, lineHeight))
    }

    /// Clicks pass through to the editor.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }
}

public import AppKit

/// The measured glass actions of a Files tab card (C51).
open class FilesActionBar: NSView {
    /// The bar's fixed height.
    package static let height = FileActionBarMetrics.height
    /// The native glass plate.
    private let glass = NSGlassEffectView()
    /// The shape and action contents on the glass.
    private let contents: FilesActionBarContents
    /// The buttons in leading-to-trailing order.
    private var controls: [NSButton] = []

    /// A glass bar for the actions the current entry supplies.
    package init(label: String, edgeColour: @escaping (NSAppearance) -> NSColor) {
        contents = FilesActionBarContents(edgeColour: edgeColour)
        super.init(frame: .zero)
        glass.cornerRadius = FileActionBarMetrics.radius
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        glass.contentView = contents
        addSubview(glass)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(label)
    }

    /// The controls and edge colour come from the host.
    public required init?(coder: NSCoder) { nil }

    /// The full width needed to fit these actions.
    package var width: CGFloat {
        Self.width(for: controls.count)
    }

    /// The measured frame for a given number of actions.
    package static func width(for count: Int) -> CGFloat {
        FileActionBarMetrics.inset * 2 + CGFloat(count) * FileActionBarMetrics.cellSide
    }

    /// Replaces the native controls only when availability changes.
    package func showControls(_ buttons: [NSButton]) {
        controls.forEach { $0.removeFromSuperview() }
        controls = buttons
        controls.forEach(contents.addSubview)
        needsLayout = true
    }

    /// The native control under a point in the bar.
    package func control(at point: CGPoint) -> NSButton? {
        let local = contents.convert(point, from: self)
        return controls.first { $0.frame.contains(local) }
    }

    /// Provides the native actions to accessibility in their visual order.
    override public func accessibilityChildren() -> [Any]? { controls }

    /// Places the native controls on a 32 pt pitch inside the glass.
    override public func layout() {
        super.layout()
        glass.frame = bounds
        contents.frame = glass.bounds
        let inset = FileActionBarMetrics.inset
        let side = FileActionBarMetrics.cellSide
        for (index, button) in controls.enumerated() {
            button.frame = CGRect(x: inset + CGFloat(index) * side, y: inset, width: side, height: side)
        }
    }
}

/// The C51 hairline on top of native glass.
private final class FilesActionBarContents: NSView {
    /// Resolves the bar's outline for the current appearance.
    private let edgeColour: (NSAppearance) -> NSColor

    /// A transparent content layer whose outline sits on top of the material.
    init(edgeColour: @escaping (NSAppearance) -> NSColor) {
        self.edgeColour = edgeColour
        super.init(frame: .zero)
    }

    /// The host supplies the dynamic outline.
    required init?(coder: NSCoder) { nil }

    /// The glass outline follows the same measured corner as its material.
    override func draw(_ dirtyRect: NSRect) {
        let half = FileActionBarMetrics.edge / 2
        let radius = FileActionBarMetrics.radius - half
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: half, dy: half), xRadius: radius, yRadius: radius)
        outline.lineWidth = FileActionBarMetrics.edge
        edgeColour(effectiveAppearance).setStroke()
        outline.stroke()
    }
}

/// Displays the measured inset C51 face behind a native Files action.
package enum FileActionTreatment {
    /// Applies native held and grid-hover input to the shared interaction plate.
    package static func show(_ layer: InteractionTreatmentLayer, in bounds: CGRect, state: InteractionState,
                             hover: NSColor) {
        let inset = FileActionBarMetrics.cellInset
        layer.show(in: bounds.insetBy(dx: inset, dy: inset), geometry: InteractionGeometry(radius: FileActionBarMetrics.cellRadius, continuous: false),
                   state: state) { plate in
            InteractionColours(fill: plate.quietOverlayAlpha(hover.alphaComponent).map { hover.withAlphaComponent($0) })
        }
    }
}

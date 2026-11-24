package import AppKit

/// The measured hover and press plate for Back, Cancel and onboarding skip actions (DESIGN 3.22.2).
nonisolated package enum SetupQuietActionMetrics {
    /// Reach of the plate past the title's native layout frame.
    package static let plate = (x: CGFloat(10), y: CGFloat(4), radius: CGFloat(6))
    /// Alpha of the disabled title.
    package static let disabledAlpha: CGFloat = 0.45

    /// Expands the native title frame to the permanent hit, hover and focus footprint.
    package static func hitFrame(for titleFrame: CGRect) -> CGRect {
        titleFrame.insetBy(dx: -plate.x, dy: -plate.y)
    }

    /// Two overlays produce the press colour while keeping the same footprint.
    package static func pressedAlpha(_ alpha: CGFloat) -> CGFloat {
        1 - (1 - alpha) * (1 - alpha)
    }

    /// Draws the one outline used for paint and keyboard focus.
    @MainActor package static func drawOutline(in rect: CGRect) {
        NSBezierPath(roundedRect: rect, xRadius: plate.radius, yRadius: plate.radius).fill()
    }
}

/// The non-accessible ink under a native setup Back or Skip action.
package final class SetupQuietActionPlate: NSView {
    /// The native role colour at hover or press, or clear at rest.
    package var fill: NSColor? {
        didSet {
            if fill != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Only the overlaid native action is an accessibility element.
    package init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Plates are built in code only.
    package required init?(coder: NSCoder) { nil }

    /// The native button covering this plate answers pointer reach.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Draws the same outline as the native action's focus mask.
    override package func draw(_ dirtyRect: NSRect) {
        guard let fill else {
            return
        }
        fill.setFill()
        SetupQuietActionMetrics.drawOutline(in: bounds)
    }
}

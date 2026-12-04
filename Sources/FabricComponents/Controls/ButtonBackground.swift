package import AppKit
package import SwiftUI

/// The C67 and C69 Settings button faces keep the same shape for paint and pointer reach.
nonisolated package enum SettingsButtonGeometry {
    /// The 36 pt C69 text action, with an 8 pt circular plate and one point outline when outlined.
    package static let text = InteractionGeometry(radius: 8, continuous: false)
    /// The resting and reached faces of the C67 Settings icon action.
    package static let icon = InteractionGeometry(radius: IconButtonShape.header.radius, continuous: false)
    /// The height of the C69 text action.
    package static let textHeight: CGFloat = 36
    /// The padding inside its title's native click area.
    package static let textPadding: CGFloat = 12
    /// The measured inside outline of the bordered variant.
    package static let outlineWidth: CGFloat = 1
}

extension InteractionGeometry {
    /// Matches the SwiftUI click outline to the same corners used by the native plate.
    package var hitShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: continuous ? .continuous : .circular)
    }
}

/// The passive backing for a native SwiftUI button. Its host keeps the title and native activation.
package struct ButtonBackground: NSViewRepresentable {
    /// The same geometry supplied to the AppKit plate and the SwiftUI hit shape.
    package let geometry: InteractionGeometry
    /// The backing role, present beneath any translucent hover or press color.
    package let fill: NSColor?
    /// The current reached or pressed overlay.
    package let overlay: NSColor?
    /// The optional inside edge.
    package let outline: NSColor?
    /// The measured edge in points.
    package let outlineWidth: CGFloat

    /// Supplies the colors of one native button face.
    package init(
        geometry: InteractionGeometry, fill: NSColor? = nil, overlay: NSColor? = nil,
        outline: NSColor? = nil, outlineWidth: CGFloat = 0
    ) {
        self.geometry = geometry
        self.fill = fill
        self.overlay = overlay
        self.outline = outline
        self.outlineWidth = outlineWidth
    }

    /// Installs the shared plate beneath a SwiftUI title or glyph.
    package func makeNSView(context: Context) -> ButtonBackgroundView {
        let view = ButtonBackgroundView(frame: .zero)
        view.show(self)
        return view
    }

    /// Changes the existing backing when the button state changes.
    package func updateNSView(_ view: ButtonBackgroundView, context: Context) {
        view.show(self)
    }
}

/// The AppKit backing for the SwiftUI style. It draws no title and has no accessibility or pointer target.
package final class ButtonBackgroundView: NSView {
    /// The current measured role and palette.
    private var face: ButtonBackground?
    /// The translucent reached or pressed role above the resting plate.
    private let stateOverlay = CALayer()

    /// Installs the unanimated button backing.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        stateOverlay.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(stateOverlay)
        setAccessibilityElement(false)
    }

    /// Backings are installed by the owning native button.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Applies the face of the current action without adding a hit target of its own.
    package func show(_ face: ButtonBackground) {
        self.face = face
        applyColours()
    }

    /// The host's native button handles all clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Fills the bounds assigned by the SwiftUI button's label.
    override package func layout() {
        super.layout()
        stateOverlay.frame = bounds
    }

    /// Refreshes the dynamic roles after a change of appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Paints both plates using the AppKit control's corner and fill renderer.
    private func applyColours() {
        guard let face else {
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            InteractionTreatmentLayer.placeFace(on: layer, geometry: face.geometry, fill: face.fill)
            InteractionTreatmentLayer.placeFace(on: stateOverlay, geometry: face.geometry, fill: face.overlay)
            layer?.borderColor = face.outline?.cgColor
            layer?.borderWidth = face.outline == nil ? 0 : face.outlineWidth
        }
    }
}

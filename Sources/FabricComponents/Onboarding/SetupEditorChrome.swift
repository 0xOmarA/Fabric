package import AppKit

/// The visible outline of a setup field or select.
nonisolated package enum SetupEditorLook: Sendable, Equatable {
    /// The editor can take focus.
    case rest
    /// The field editor or select has keyboard focus.
    case focused
    /// The submitted entry was refused.
    case refused
}

/// The host's colour roles for one editor state and appearance.
package struct SetupEditorPalette {
    /// The resting fill from the card.
    package let fill: NSColor
    /// The inside edge's current colour.
    package let edge: NSColor
    /// The colour of the halo, including its opacity, when shown.
    package let halo: NSColor?

    /// Resolves paint without changing the native field.
    package init(fill: NSColor, edge: NSColor, halo: NSColor?) {
        self.fill = fill
        self.edge = edge
        self.halo = halo
    }
}

/// The border, fill and halo shared by the setup inputs and select. Native controls live above this decoration.
@MainActor
package final class SetupEditorChrome {
    /// The outer halo, absent at rest.
    private let halo = CALayer()
    /// The inner face.
    package let plate = CALayer()
    /// The application's shared inside edge.
    private let edge: CAShapeLayer
    /// Places the existing continuous outline at its fixed stroke width.
    private let placeEdge: (CGRect, CGFloat, CGFloat, CGColor) -> Void

    /// Uses the application's current inside-edge implementation.
    package init(edge: CAShapeLayer, placeEdge: @escaping (CGRect, CGFloat, CGFloat, CGColor) -> Void) {
        self.edge = edge
        self.placeEdge = placeEdge
    }

    /// The editor's layers are installed in hit-test order between the host and the native control.
    package func install(in layer: CALayer?) {
        layer?.addSublayer(halo)
        layer?.addSublayer(plate)
        layer?.addSublayer(edge)
    }

    /// Colour of the edge currently in view.
    package var edgeColour: CGColor? {
        edge.isHidden ? nil : edge.strokeColor
    }

    /// Colour of the halo currently in view.
    package var haloColour: CGColor? {
        halo.isHidden ? nil : halo.borderColor
    }

    /// Paints the face without animating focus edges between native input states.
    package func show(box: CGRect, radius: CGFloat, bounds: CGRect, palette: SetupEditorPalette) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.frame = box
        plate.cornerRadius = radius
        plate.cornerCurve = .continuous
        plate.backgroundColor = palette.fill.cgColor
        placeEdge(box, radius, SetupEditorMetrics.edge, palette.edge.cgColor)
        halo.frame = bounds
        halo.cornerRadius = radius + SetupEditorMetrics.halo
        halo.cornerCurve = .continuous
        halo.borderWidth = SetupEditorMetrics.halo
        halo.borderColor = palette.halo?.cgColor
        halo.isHidden = palette.halo == nil
        CATransaction.commit()
    }
}

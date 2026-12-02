public import AppKit
internal import SwiftUI

/// The selection a list or control passes its interaction decoration.
nonisolated package enum InteractionSelection: Sendable, Equatable {
    /// No current selection.
    case unselected
    /// The selected action or row in a key window.
    case key
    /// The same selection while its window is inactive.
    case inactive
}

/// Input routes feed the same state to a row's or control's decoration.
nonisolated package struct InteractionState: Sendable, Equatable {
    /// Whether the action can be reached.
    package var isEnabled: Bool
    /// Whether the pointer is over an actionable point.
    package var isHovered: Bool
    /// Whether a cancellable press is in progress.
    package var isPressed: Bool
    /// The selected value or key row.
    package var selection: InteractionSelection
    /// The keyboard or accessible focus that the placement draws.
    package var isFocused: Bool

    /// Starts a treatment at rest unless the host registers a current selection or input state.
    package init(
        isEnabled: Bool = true, isHovered: Bool = false, isPressed: Bool = false,
        selection: InteractionSelection = .unselected, isFocused: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.isHovered = isHovered
        self.isPressed = isPressed
        self.selection = selection
        self.isFocused = isFocused
    }

    /// Disabled, selection, press, hover and rest are ordered consistently. Focus overlays the resulting plate.
    package var plate: InteractionPlate {
        guard isEnabled else {
            return .disabled
        }
        switch selection {
        case .key: return .selected
        case .inactive: return .selectedInactive
        case .unselected: return isPressed ? .pressed : isHovered ? .hovered : .rest
        }
    }

    /// A disabled action has no visible keyboard focus treatment.
    package var drawsFocus: Bool {
        isEnabled && isFocused
    }
}

/// Which one of a placement's role colours to resolve.
nonisolated package enum InteractionPlate: Sendable, Equatable, CaseIterable {
    /// The normal face.
    case rest
    /// The pointer reaches an available action.
    case hovered
    /// The native control is tracking a press inside its hit area.
    case pressed
    /// The active selection.
    case selected
    /// The retained selection in a nonkey window.
    case selectedInactive
    /// The action is unavailable.
    case disabled

    /// Quiet actions use one wash on hover and the same wash twice on press. Focus has its own outline.
    package func quietOverlayAlpha(_ hover: CGFloat) -> CGFloat? {
        switch self {
        case .hovered: hover
        case .pressed: 1 - (1 - hover) * (1 - hover)
        case .rest, .selected, .selectedInactive, .disabled: nil
        }
    }
}

/// The inside or outside focus lines measured by a placement.
nonisolated package struct InteractionFocusGeometry: Sendable {
    /// The line width of the focus edge.
    package let width: CGFloat
    /// The edge's centre from the plate boundary. A negative inset is outside.
    package let inset: CGFloat
    /// The width of the halo outside the edge, if any.
    package let halo: CGFloat

    /// Preserves the measured placement of the focus edge and any adjoining halo.
    package init(width: CGFloat, inset: CGFloat, halo: CGFloat = 0) {
        self.width = width
        self.inset = inset
        self.halo = halo
    }
}

/// The geometry of one measured plate. The host hands over the visible plate bounds, including any row gutters.
nonisolated package struct InteractionGeometry: Sendable {
    /// The plate's measured corner radius.
    package let radius: CGFloat
    /// Whether the corners use the continuous curve.
    package let continuous: Bool
    /// The optional focus edge and halo.
    package let focus: InteractionFocusGeometry?

    /// A plate with the shape used by its placement's hit target and focus decoration.
    package init(radius: CGFloat, continuous: Bool, focus: InteractionFocusGeometry? = nil) {
        self.radius = radius
        self.continuous = continuous
        self.focus = focus
    }
}

/// Resolves the colours appropriate to one appearance and state.
package struct InteractionColours {
    /// The plate's fill. A nil fill shows the containing surface through the plate.
    package let fill: NSColor?
    /// The focus line.
    package let focus: NSColor?
    /// The halo, including its intended opacity.
    package let halo: NSColor?

    /// Supplies role colours from the host's existing palette.
    package init(fill: NSColor?, focus: NSColor? = nil, halo: NSColor? = nil) {
        self.fill = fill
        self.focus = focus
        self.halo = halo
    }
}

/// Draws one measured interaction surface. Adopt this layer in a row or control, supply its measured bounds and palette,
/// then update its state from the active pointer, native control, list selection and focus.
nonisolated package final class InteractionTreatmentLayer: CALayer {
    /// The plate below any focus decoration.
    private let plate = CAShapeLayer()
    /// The outer focus halo.
    private let halo = CAShapeLayer()
    /// The sharper line closest to the plate.
    private let focus = CAShapeLayer()

    /// Sets up a decoration that never animates between state updates.
    override package init() {
        super.init()
        actions = ["bounds": NSNull(), "position": NSNull()]
        for shape in [plate, halo, focus] {
            shape.actions = [
                "bounds": NSNull(), "position": NSNull(), "path": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull(), "lineWidth": NSNull(),
                "hidden": NSNull(),
            ]
            addSublayer(shape)
        }
        halo.fillColor = nil
        focus.fillColor = nil
    }

    /// A presentation layer copies the model's current sublayers.
    override package init(layer: Any) {
        super.init(layer: layer)
    }

    /// The host installs the decoration in code.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Uses the same current geometry for plate, selected fill, focus edge and halo.
    @MainActor package func show(
        in rect: CGRect, geometry: InteractionGeometry, state: InteractionState,
        colours: (InteractionPlate) -> InteractionColours
    ) {
        let palette = colours(state.plate)
        frame = rect
        let face = CGRect(origin: .zero, size: rect.size)
        plate.frame = face
        plate.path = Self.outline(face, radius: geometry.radius, continuous: geometry.continuous)
        plate.fillColor = palette.fill?.cgColor
        guard state.drawsFocus, let outline = geometry.focus, let ink = palette.focus else {
            focus.isHidden = true
            halo.isHidden = true
            return
        }
        let inset = outline.inset
        focus.frame = face
        focus.isHidden = false
        focus.strokeColor = ink.cgColor
        focus.lineWidth = outline.width
        focus.path = Self.outline(face.insetBy(dx: inset, dy: inset), radius: geometry.radius - inset, continuous: geometry.continuous)
        halo.isHidden = outline.halo == 0 || palette.halo == nil
        let haloInset = inset - (outline.width + outline.halo) / 2
        halo.frame = face
        halo.strokeColor = palette.halo?.cgColor
        halo.lineWidth = outline.halo
        halo.path = Self.outline(face.insetBy(dx: haloInset, dy: haloInset), radius: geometry.radius - haloInset, continuous: geometry.continuous)
    }

    /// Applies a plate to an existing layer when its host already owns the native focus ring.
    @MainActor package static func placeFace(on layer: CALayer?, geometry: InteractionGeometry, fill: NSColor?) {
        layer?.cornerRadius = geometry.radius
        layer?.cornerCurve = geometry.continuous ? .continuous : .circular
        layer?.backgroundColor = fill?.cgColor
    }

    /// Builds the plate or focus outline at the supplied inset and reduced corner radius.
    private static func outline(_ rect: CGRect, radius: CGFloat, continuous: Bool) -> CGPath {
        let clamped = max(0, min(radius, rect.width / 2, rect.height / 2))
        return RoundedRectangle(cornerRadius: clamped, style: continuous ? .continuous : .circular).path(in: rect).cgPath
    }
}

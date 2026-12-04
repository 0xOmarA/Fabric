public import AppKit

/// The C36 overflow disclosure ("3 more…"): a native text button with a quiet rest face and a pointer plate. A line's
/// dismiss ✕ is an icon button (`IconButtonView`).
open class StatusPlateButton: ActionButtonView {
    /// A resolved hover fill from the sidebar or detail card.
    private let hoverInk: (NSAppearance) -> NSColor
    /// Whether a pointer can currently activate this control.
    private var isHovered = false {
        didSet { paint() }
    }
    /// The native cell is tracking a press.
    private var isPressed = false {
        didSet { paint() }
    }

    /// A text button whose plate is `hover` under the pointer; the host sets its native title.
    package init(hover: @escaping (NSAppearance) -> NSColor) {
        hoverInk = hover
        super.init(frame: .zero)
        reach = .local
        isBordered = false
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        paint()
    }

    /// Controls are composed from their current status and colour roles.
    public required init?(coder: NSCoder) { nil }

    /// The pointer adapter has verified this button is the actual hit.
    package func setHovered(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The position of the native click's tracking under the pointer.
    override public func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// The open-state plate is clear at rest. Pressing doubles the hover opacity.
    package static func plate(for state: ButtonFaceState, hover: NSColor) -> NSColor {
        switch state {
        case .rest: .clear
        case .hovered: hover
        case .pressed: hover.withAlphaComponent(min(1, hover.alphaComponent * 2))
        }
    }

    /// Paints the effective appearance when the native window changes tone.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Draws the measured plate.
    private func paint() {
        let state: ButtonFaceState = isPressed ? .pressed : isHovered ? .hovered : .rest
        layer?.backgroundColor = Self.plate(for: state, hover: hoverInk(effectiveAppearance)).cgColor
    }
}

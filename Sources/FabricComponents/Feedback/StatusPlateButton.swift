public import AppKit

/// A C36 native overflow or dismiss button with a quiet rest face and a pointer plate.
open class StatusPlateButton: ActionButtonView {
    /// The C36 dismissal mark inside its fixed hit target.
    package static let dismissMarkSize: CGFloat = 10

    /// A resolved hover fill from the sidebar or detail card.
    private let hoverInk: (NSAppearance) -> NSColor
    /// The optional dismiss mark's dynamic tint.
    private let iconInk: ((NSAppearance) -> NSColor)?
    /// Whether a pointer can currently activate this control.
    private var isHovered = false {
        didSet { paint() }
    }
    /// The native cell is tracking a press.
    private var isPressed = false {
        didSet { paint() }
    }
    /// Reports when the control becomes or stops being first responder.
    package var focusChanged: (Bool) -> Void = { _ in }

    /// The text control uses its native title. An icon control receives its resolved actual mark.
    package init(icon: NSImage? = nil, hover: @escaping (NSAppearance) -> NSColor, iconInk: ((NSAppearance) -> NSColor)? = nil) {
        hoverInk = hover
        self.iconInk = iconInk
        super.init(frame: .zero)
        reach = .local
        isBordered = false
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        if iconInk != nil {
            image = icon
            imagePosition = .imageOnly
        }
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

    /// Keeps a dismiss mark visible when keyboard focus is on its target.
    override public func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            focusChanged(true)
        }
        return became
    }

    /// Returns a dismiss mark to its pointer-dependent state.
    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusChanged(false)
        }
        return resigned
    }

    /// Draws the single measured plate for both button labels.
    private func paint() {
        let state: ButtonFaceState = isPressed ? .pressed : isHovered ? .hovered : .rest
        layer?.backgroundColor = Self.plate(for: state, hover: hoverInk(effectiveAppearance)).cgColor
        if let iconInk {
            contentTintColor = iconInk(effectiveAppearance)
        }
    }
}

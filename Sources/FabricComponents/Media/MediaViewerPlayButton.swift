public import AppKit

/// The viewer's 24 pt Play and Stop circle over an animated picture. It keeps the native button's click, key and
/// accessibility behaviour and paints the shared rest, hover and pressed precedence (B-93), so a press shows on
/// pointer-down, a drag out cancels it, and the hover returns when the pointer comes back.
open class MediaViewerPlayButton: ActionButtonView {
    /// The circle's fill for each plate, resolved by the viewer in its own appearance.
    package var plateColour: (InteractionPlate) -> NSColor? = { _ in nil } {
        didSet { needsDisplay = true }
    }
    /// Whether the pointer is over the circle.
    package private(set) var isHovered = false
    /// The area that reports the pointer entering and leaving, including during a held drag.
    private var hoverArea: NSTrackingArea?

    /// A borderless circle with no title; the viewer gives it its symbol and name.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: MediaViewerMetrics.playSide, height: MediaViewerMetrics.playSide))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        setButtonType(.momentaryChange)
        wantsLayer = true
    }

    /// The viewer builds its controls in code.
    public required init?(coder: NSCoder) { nil }

    /// The press repaints the circle as AppKit tracks it.
    override open var isHighlighted: Bool {
        didSet { needsDisplay = true }
    }

    /// An unavailable control shows neither hover nor press.
    override open var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    /// Follows the visible circle, also while the button is held, in any window, as the transcript's hover does.
    override open func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea {
            removeTrackingArea(hoverArea)
        }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    /// The pointer reached the circle.
    override open func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    /// The pointer left the circle.
    override open func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    /// Sets the hover from the tracking area, or from a host that knows the pointer's place.
    package func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        needsDisplay = true
    }

    /// The layer paints the plate.
    override open var wantsUpdateLayer: Bool { true }

    /// Applies the shared precedence: disabled, then pressed, then hovered, then rest.
    override open func updateLayer() {
        let state = InteractionState(isEnabled: isEnabled, isHovered: isHovered, isPressed: isHighlighted)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            InteractionTreatmentLayer.placeFace(
                on: layer, geometry: InteractionGeometry(radius: MediaViewerMetrics.playSide / 2, continuous: false),
                fill: plateColour(state.plate))
        }
    }

    /// The circle's fill for `plate`: the rest fill made denser by the hover and press steps of the viewer's tokens.
    package static func fill(_ rest: NSColor, for plate: InteractionPlate) -> NSColor {
        let step: CGFloat = switch plate {
        case .hovered: MediaViewerMetrics.playHoverStep
        case .pressed, .selected, .selectedInactive: MediaViewerMetrics.playPressedStep
        case .rest, .disabled: 0
        }
        return rest.withAlphaComponent(min(MediaViewerMetrics.visibleOpacity, rest.alphaComponent + step))
    }
}

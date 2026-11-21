package import AppKit

/// A transparent outlined action for the results page's empty and retry states (DESIGN.md §3.6.8.6).
/// Hover and press use the shared outlined control's states, and the keyboard uses its AppKit focus ring.
package final class SearchOutlinedButton: NSButton, PointerHoverable {
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the button.
    package private(set) var isHovered = false {
        didSet { refresh() }
    }
    /// Whether the mouse is down on it: the cell's tracking highlights it.
    package private(set) var isPressed = false {
        didSet { refresh() }
    }

    /// Shows or drops the hover fill as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed fill follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// The state the button draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// An outlined button whose title and action follow the page state.
    init() {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = ContentButtonStyle.outlined.radius
        layer?.borderWidth = SearchPageControlMetrics.outline
        title = ""
        font = ContentButtonStyle.outlined.font
        pointerHover.install(on: self)
        pointerHand.install(on: self)
        refresh()
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the edge and the title's colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// Whether the button can be pressed; a disabled one draws at the system's disabled look and takes no hover.
    override package var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
            }
            refresh()
        }
    }

    /// The edge, the fill and the title in the button's appearance.
    func refresh() {
        let appearance = DesignAppearance(effectiveAppearance)
        // At rest the button keeps no fill of its own, as before, so the card shows through; hovered and pressed take the
        // outlined button's fills.
        let fill = lookState == .rest ? nil : ContentButtonLook.fill(of: .outlined, in: lookState, appearance: appearance)
        layer?.backgroundColor = (fill ?? .clear).cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = FabricColor.color(.controlEdge).cgColor
            let ink = FabricColor.color(isEnabled ? .bodyText : .metaText)
            contentTintColor = ink
            attributedTitle = NSAttributedString(
                string: title, attributes: [.font: ContentButtonStyle.outlined.font, .foregroundColor: ink])
        }
    }
}

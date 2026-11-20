package import AppKit

/// An outlined button: a 1 pt `controlEdge` capsule of radius `radius` around its title; `rowHover` while the pointer is
/// over it where a click reaches it and that fill once more while it is pressed (C67's outlined button), the pointing
/// hand there, and the keyboard's 2 pt `focusRing` edge while the arrows have its row selected.
package final class SearchOutlinedButton: NSButton, PointerHoverable {
    /// The corner radius.
    private let radius: CGFloat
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
    /// Whether the arrows have its row selected.
    package var keyboardChosen = false {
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

    /// An outlined button titled `title` with `symbol` before it.
    init(title: String, symbol: SymbolName?, radius: CGFloat, target: AnyObject?, action: Selector?) {
        self.radius = radius
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.borderWidth = 1
        self.title = title
        if let symbol {
            image = FabricSymbol.image(SymbolUse(symbol, 12.5, .semibold))
            imagePosition = .imageLeading
            imageHugsTitle = true
        }
        font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        self.target = target
        self.action = action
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
        layer?.borderWidth = keyboardChosen ? 2 : 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = keyboardChosen ? FabricColor.color(.focusRing).cgColor : FabricColor.color(.controlEdge).cgColor
            let ink = FabricColor.color(isEnabled ? .bodyText : .metaText)
            contentTintColor = ink
            attributedTitle = NSAttributedString(
                string: title, attributes: [.font: FabricFont.font(size: 13, weight: .semibold, design: .standard), .foregroundColor: ink])
        }
    }
}

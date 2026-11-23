package import AppKit
package import FabricComponents

/// A setup page's button that answers the pointer as DESIGN 3.22.2 says ("Hover, press and pointer"): hovered where
/// the pointer is over it and a click would reach it (`PointerHover`), pressed while AppKit tracks a click on it with
/// the pointer inside (its cell's highlight), and showing the pointing hand while hovered (`PointerCursor`), as
/// everything a click acts on does. A disabled button is never hovered and keeps the arrow. A subclass draws the two
/// states in `pointerStateChanged()`.
///
/// ```swift
/// final class Quiet: SetupPointerButton {
///     override func pointerStateChanged() { plate.isHidden = !(isHovered || isPressed) }
/// }
/// ```
@MainActor
package class SetupPointerButton: ActionButtonView, PointerHoverable {
    /// The hover, by the rule of `receivesClick(at:)`, active while the app is.
    package let hover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand while hovered.
    package let pointerCursor = PointerCursor()
    /// Whether the pointer is over the button where a click would reach it, while the button is enabled.
    package private(set) var isHovered = false
    /// Whether a click on the button is being tracked with the pointer inside it.
    package private(set) var isPressed = false

    /// A button whose hover and press are followed.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        hover.install(on: self)
        (cell as? SetupPointerButtonCell)?.highlightChanged = { [weak self] pressed in
            self?.pressChanged(pressed)
        }
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cell that reports the press.
    override package class var cellClass: AnyClass? {
        get { SetupPointerButtonCell.self }
        set {}
    }

    /// A disabled button drops its hover and its hand.
    override package var isEnabled: Bool {
        didSet {
            if !isEnabled {
                pointerHoverChanged(false)
            }
        }
    }

    /// The pointer came over the button where a click would reach it, or left it.
    package func pointerHoverChanged(_ hovered: Bool) {
        let shown = hovered && isEnabled
        if shown {
            pointerCursor.follow(.pointingHand)
        } else {
            pointerCursor.leave()
        }
        guard shown != isHovered else {
            return
        }
        isHovered = shown
        pointerStateChanged()
    }

    /// A click: AppKit tracks it until the button is released, then the press is whatever the cell's highlight is now,
    /// so no route AppKit ends the press by leaves the button pressed.
    override package func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        pressChanged(cell?.isHighlighted ?? false)
    }

    /// The cell's highlight changed: AppKit tracks a click with the pointer inside the button, or stopped.
    private func pressChanged(_ pressed: Bool) {
        guard pressed != isPressed else {
            return
        }
        isPressed = pressed
        pointerStateChanged()
    }

    /// The hover or the press changed: the subclass redraws.
    package func pointerStateChanged() {}
}

/// The cell of a `SetupPointerButton`: tells the button when AppKit highlights it, which it does while it tracks a
/// click with the pointer inside the button. AppKit sets the highlight by two routes, and the cell reports both: the
/// setter (`NSButton.highlight(_:)`, how a real click's press begins) and `highlight(_:withFrame:in:)`, which sets the
/// flag without the setter (how AppKit's click tracking ends the press). A cell that heard only the setter kept every
/// clicked rail tile pressed, drawn with the chosen fill, after the click (row K13, 2026-11-17). The button keeps the
/// state and ignores a report that changes nothing.
package class SetupPointerButtonCell: NSButtonCell {
    /// Hears the highlight each time AppKit sets it.
    final var highlightChanged: (@MainActor (Bool) -> Void)?

    /// The highlight AppKit sets while it tracks a click, by the setter.
    override package var isHighlighted: Bool {
        didSet {
            highlightChanged?(isHighlighted)
        }
    }

    /// The highlight AppKit sets while it tracks a click, past the setter.
    override package func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        super.highlight(flag, withFrame: cellFrame, in: controlView)
        highlightChanged?(isHighlighted)
    }
}

package import AppKit
package import FabricComponents

/// The details checkbox's existing entry point for AppKit target/action and row layout.
package final class DetailsCheckbox: FabricChoiceMark {
    /// The measured square's side.
    package static let side: CGFloat = ChoiceMarkVariant.details.side
    /// The space from the heading label's frame to the start of its text.
    static let headingTextInset: CGFloat = 2
    /// The distance from the square's leading edge to the sentence label's frame.
    static let sentenceIndent: CGFloat = 25

    /// The current checkbox value read by the room action's sender.
    package var isOn: Bool {
        get { isChecked }
        set { isChecked = newValue }
    }

    /// A checkbox, on or off, read by VoiceOver as the label.
    package init(isOn: Bool, label: String) {
        super.init(variant: .details, isOn: isOn, label: label)
    }

    /// Checkboxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// Binds the channel-details select to its existing type, roles and cursor.
package final class DetailsSelectBox: CommandSelectView, PointerHoverable {
    /// The measured select face.
    package static let height = SelectMetrics.height
    /// The widest the box grows in a details card.
    package static let maximumWidth: CGFloat = 224
    /// The pointing hand where a click on the box acts.
    package let pointerHand = PointerHand()
    /// Tracks the same click reach as the other native controls.
    private let hover = PointerHover(activity: .activeInActiveApp)

    /// The current native menu used by details hosts.
    package var choices: NSMenu {
        get { commandMenu }
        set { commandMenu = newValue }
    }

    /// The current selected words, including the accessible value.
    package var choice: String {
        get { committedChoice }
        set { committedChoice = newValue }
    }

    /// The current width of the native select face.
    package var fittingWidth: CGFloat { measuredWidth }

    /// Whether AppKit is tracking the command menu.
    package var isPressed: Bool { menuIsOpen }

    /// Presents the native command menu or records its shape in a focused test.
    package var present: @MainActor (NSMenu, CGPoint, NSView) -> Void {
        get { menuPresenter }
        set { menuPresenter = newValue }
    }

    /// A box showing `choice` that opens `choices`, read by VoiceOver as `label`.
    package init(choice: String, choices: NSMenu, label: String) {
        let edge = InsideEdgeLayer()
        super.init(
            choice: choice, choices: choices, label: label, title: detailsLabel("", font: DetailsType.row),
            glyph: FabricSymbol.image(SymbolUse(.chevronDown, 10, .semibold)), maximumWidth: Self.maximumWidth, edgeLayer: edge,
            placeEdge: { bounds, radius, colour in
                edge.place(in: bounds, radius: radius, width: SelectMetrics.outlineWidth, colour: colour.cgColor)
            },
            colours: { native, state in
                let appearance = DesignAppearance(native)
                return SelectColours(
                    fill: ContentButtonLook.fill(of: .outlined, in: ContentButtonState(state), appearance: appearance),
                    edge: FabricColor.resolved(.controlEdge, in: appearance).color, ink: FabricColor.resolved(.bodyText, in: appearance).color)
            })
        pointerHand.install(on: self)
        hover.install(on: self)
        onPressChange = { HoverWork.lookChanges += 1 }
    }

    /// Refreshes the tracking area when the box's visible reach changes.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.install(on: self)
    }

    /// Passes actual pointer reach to the kit face.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// Boxes are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

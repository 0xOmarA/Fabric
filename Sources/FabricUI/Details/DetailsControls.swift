package import AppKit
package import FabricComponents

/// Slack's checkbox, as its channel details draw "Channel member suggestions" (`channel-header/043`): a 14 pt square,
/// radius 3, filled in `checkboxOn` (Slack's own choice blue, sampled at #0275FF) with a `prefsChoiceMark` check while on (white in
/// light, Slack's dark ink on its pale blue in dark), a 1 pt `controlEdge` outline on `cardBackground` while off.
/// A click or Space turns it; its action follows, and VoiceOver reads it as a checkbox.
package final class DetailsCheckbox: NSButton {
    /// The square's side.
    package static let side: CGFloat = 14
    /// The space from the heading label's frame to the start of its text.
    static let headingTextInset: CGFloat = 2
    /// The distance from the square's leading edge to the sentence label's frame.
    static let sentenceIndent: CGFloat = 25
    /// The pointing hand where a click on the box acts.
    package let pointerHand = PointerHand()

    /// Whether it is checked.
    package var isOn: Bool {
        get { state == .on }
        set {
            state = newValue ? .on : .off
            needsDisplay = true
        }
    }

    /// A checkbox, on or off, read by VoiceOver as `label`.
    package init(isOn: Bool, label: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setButtonType(.switch)
        isBordered = false
        title = ""
        imagePosition = .noImage
        state = isOn ? .on : .off
        focusRingType = .exterior
        setVoiceOverRole(.checkBox)
        setVoiceOverLabel(label)
        pointerHand.install(on: self)
    }

    /// The square the box draws in.
    private var box: CGRect {
        CGRect(x: 0, y: (bounds.height - Self.side) / 2, width: Self.side, height: Self.side)
    }

    /// The focus ring follows the rounded square: the box draws itself with no title or image, so AppKit has no shape of
    /// its own for it.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        box
    }

    /// Checkboxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The square and, while on, the check.
    override package func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance)
        let box = self.box
        if isOn {
            FabricColor.resolved(.checkboxOn, in: appearance).color.setFill()
            NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
            let check = NSBezierPath()
            check.lineWidth = 2
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            let flipped = isFlipped
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: box.minX + x, y: flipped ? box.minY + y : box.maxY - y)
            }
            check.move(to: point(3.4, 7.2))
            check.line(to: point(6, 9.8))
            check.line(to: point(10.8, 4.4))
            FabricColor.resolved(.prefsChoiceMark, in: appearance).color.setStroke()
            check.stroke()
        } else {
            let outline = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            FabricColor.resolved(.cardBackground, in: appearance).color.setFill()
            outline.fill()
            outline.lineWidth = 1
            FabricColor.resolved(.metaText, in: appearance).color.setStroke()
            outline.stroke()
        }
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Accessibility's value: 1 while checked.
    override package func accessibilityValue() -> Any? {
        isOn ? 1 : 0
    }
}

/// Binds the channel-details select to its existing type, roles and cursor.
package final class DetailsSelectBox: CommandSelectView {
    /// The measured select face.
    package static let height = SelectMetrics.height
    /// The widest the box grows in a details card.
    package static let maximumWidth: CGFloat = 224
    /// The pointing hand where a click on the box acts.
    package let pointerHand = PointerHand()

    /// A box showing `choice` that opens `choices`, read by VoiceOver as `label`.
    package init(choice: String, choices: NSMenu, label: String) {
        let edge = InsideEdgeLayer()
        super.init(
            choice: choice, choices: choices, label: label, title: detailsLabel("", font: DetailsType.row),
            glyph: FabricSymbol.image(SymbolUse(.chevronDown, 10, .semibold)), maximumWidth: Self.maximumWidth, edgeLayer: edge,
            placeEdge: { bounds, radius, colour in
                edge.place(in: bounds, radius: radius, width: SelectMetrics.outlineWidth, colour: colour.cgColor)
            },
            colours: { native, pressed in
                let appearance = DesignAppearance(native)
                return SelectColours(
                    fill: ContentButtonLook.fill(of: .outlined, in: pressed ? .pressed : .rest, appearance: appearance),
                    edge: FabricColor.resolved(.controlEdge, in: appearance).color, ink: FabricColor.resolved(.bodyText, in: appearance).color)
            })
        pointerHand.install(on: self)
        onPressChange = { HoverWork.lookChanges += 1 }
    }

    /// Boxes are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

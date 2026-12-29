package import AppKit
package import FabricComponents
internal import FabricStrings
internal import FabricTextLayout

/// The top-down native host used by the composer's existing adapters.
package typealias ComposerFlippedView = FlippedContainerView

/// Resolves the app's composer colours for the kit's shared plate.
package class ComposerFillView: ComposerSurfacePlate {
    /// The app role for the plate's background.
    package var fill: ColourRole? {
        didSet { needsDisplay = true }
    }
    /// The app role for its optional inside border.
    package var edge: ColourRole? {
        didSet { needsDisplay = true }
    }
    /// The radius in the placement's design tokens.
    package var radius: CGFloat {
        get { plateRadius }
        set { plateRadius = newValue }
    }

    /// Installs the caller's theme roles and measured radius.
    package init(fill: ColourRole?, radius: CGFloat, edge: ColourRole? = nil) {
        self.fill = fill
        self.edge = edge
        super.init(radius: radius) { (nil, nil) }
        colours = { [weak self] in
            (self?.fill.map { FabricColor.color($0) }, self?.edge.map { FabricColor.color($0) })
        }
    }
}

extension ComposerPickerCard {
    /// Both inline pickers draw the focus halo outside the field, clear of the editor's clipping.
    func drawPickerSearch(_ field: NSTextField, in surround: ComposerFillView) {
        let box = surround.frame
        let radius = surround.radius
        if field.currentEditor() != nil {
            let halo = ComposerEmojiFrames.searchHalo + 1
            FabricColor.color(.pickerSearchHalo).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: -halo, dy: -halo), xRadius: radius + halo, yRadius: radius + halo).fill()
            FabricColor.color(.pickerSearchFocus).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: -1, dy: -1), xRadius: radius + 1, yRadius: radius + 1).fill()
            FabricColor.color(.cardBackground).setFill()
            NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        } else {
            FabricColor.color(.pickerSearchEdge).setStroke()
            let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            edge.lineWidth = 1
            edge.stroke()
        }
    }
}

/// The window's Send adapter supplies theme roles, pointing-hand feedback, and the shell's key loop.
package final class ComposerSendButton: ComposerSendAction, PointerHoverable {
    /// Supplies the hand when the pointer reaches the button, only while the draft can be sent (B-121).
    package let pointerHand = PointerHand()
    /// Watches the button's actual hit target, as the tool buttons do, so the real pointer reaches the hover face
    /// (B-112).
    package let pointerHover = PointerHover()

    /// Slack's composer green, which is not its dialogs' button green, a step darker under the pointer and two while pressed.
    package static func fill(in state: ContentButtonState, appearance: DesignAppearance) -> NSColor {
        let base = FabricColor.resolved(.primaryGreen, in: appearance).color
        let steps: CGFloat = switch state {
        case .rest: 0
        case .hovered: 1
        case .pressed: 2
        }
        return steps == 0 ? base : base.blended(withFraction: ContentButtonLook.filledStep * steps, of: .black) ?? base
    }

    /// The glyph shared by conversation and thread Send actions.
    private static let sendArrow = ComposerToolMotion.icon(.send)

    /// Registers the shared Send face with the host window's input policy.
    package init(labeled: Bool = false) {
        super.init(image: Self.sendArrow, label: L10n.composerSend(), titleFont: labeled ? ContentButtonStyle.outlined.font : nil) { appearance, emphasis, state in
            let design = DesignAppearance(appearance)
            switch emphasis {
            case .idle:
                return ContentButtonColours(fill: nil, ink: FabricColor.resolved(labeled ? .composerPlaceholder : .composerGlyphIdle, in: design).color)
            case .secondary:
                let ink = FabricColor.resolved(design.isDark ? .presenceOnline : .primaryGreen, in: design).color
                return ContentButtonColours(fill: ink.withAlphaComponent(0.10), ink: ink)
            case .primary:
                return ContentButtonColours(
                    fill: Self.fill(in: ContentButtonState(state), appearance: design), ink: FabricColor.resolved(.onPrimary, in: design).color)
            }
        }
        keyboardNavigation = { [weak self] in
            guard let self else { return false }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHand.install(on: self) { [weak self] in
            guard let self else { return false }
            return self.isEnabled && self.isTinted
        }
        pointerHover.install(on: self)
    }

    /// The pointer came onto or left the button's hit target: the face follows; it shows hover only while sendable.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// The Send action is attached in code.
    package required init?(coder: NSCoder) { nil }
}

/// Where the focus came from when the field took it: Tab, Shift-Tab and F6 are the keyboard's ways in; a click, a
/// keystroke that forwards typing from the transcript, or the app placing the focus are not.
nonisolated package enum ComposerFocusSource {
    /// The key codes of Tab and F6.
    private static let keys: Set<UInt16> = [48, 97]

    /// Whether `event` moved the focus by keyboard navigation.
    package static func isKeyboard(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else {
            return false
        }
        return keys.contains(event.keyCode)
    }
}

/// A band across the top of the message box (DESIGN.md 3.11.8): Slack's toolbar band (`composerBand`, none in dark, as
/// Slack draws its toolbar), with a 1 pt `composerEdge` rule along the bottom when it is a context row, which Slack
/// attaches to its box the same way.
package class ComposerBandView: ComposerFillView {
    /// The rule along the bottom.
    private let rule = ComposerFillView(fill: .composerEdge, radius: 0)

    /// A band, ruled underneath when `ruled`.
    package init(ruled: Bool) {
        super.init(fill: .composerBand, radius: 0)
        rule.isHidden = !ruled
        addSubview(rule)
    }

    /// The rule along the bottom edge.
    override package func layout() {
        super.layout()
        rule.frame = CGRect(x: 0, y: bounds.height - ComposerFieldMetrics.edge, width: bounds.width, height: ComposerFieldMetrics.edge)
    }
}

/// The replacement bar's compact C60 capsule uses the kit's native text action.
package final class ComposerBarButton: ContentButtonView, PointerHoverable {
    /// These actions replace the composer and share its pointer feedback.
    package let pointerHover = PointerHover()

    /// Whether this moves the replacement state forward.
    package let isForward: Bool
    /// The capsule height in the replacement bar.
    package static let height = ComposerTextActionMetrics.height
    /// Adopts the shell's pointer reach.
    private let pointerHand = PointerHand()

    /// Creates the themed primary or ordinary replacement action.
    package init(title: String, forward: Bool) {
        isForward = forward
        let edge = InsideEdgeLayer()
        let font = FabricFont.font(size: ComposerTextActionMetrics.titleSize, weight: .semibold, design: .standard)
        let metrics = ContentButtonMetrics(
            height: Self.height, radius: Self.height / 2, padding: ComposerTextActionMetrics.capsulePadding,
            outlineWidth: forward ? 0 : ComposerFieldMetrics.edge)
        // A disabled action looks disabled (an invitation's Join on its way keeps its buttons in place, unusable): the
        // primary takes the disabled primary's fill and title, an ordinary one its label at half strength.
        let palette = ContentButtonPalette { appearance, state, enabled in
            let design = DesignAppearance(appearance)
            let face = enabled ? ContentButtonState(state) : .rest
            let fill: NSColor?
            if forward {
                fill = enabled ? ComposerSendButton.fill(in: face, appearance: design) : FabricColor.resolved(.primaryDisabledFill, in: design).color
            } else {
                let label = FabricColor.resolved(.glassLabel, in: design).color
                fill = switch face {
                case .rest: FabricColor.resolved(.glassFill, in: design).color
                case .hovered: label.withAlphaComponent(0.12)
                case .pressed: label.withAlphaComponent(0.2)
                }
            }
            let ink = forward
                ? FabricColor.resolved(enabled ? .onPrimary : .primaryDisabledText, in: design).color
                : FabricColor.resolved(.glassLabel, in: design).color.withAlphaComponent(enabled ? 1 : 0.4)
            return ContentButtonColours(
                fill: fill, ink: ink,
                edge: forward ? nil : FabricColor.resolved(.hairline, in: design).color, keepsInkWhenDisabled: true)
        }
        super.init(
            .title(title, font), metrics: metrics, edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: palette
        )
        setButtonType(.momentaryPushIn)
        setVoiceOverLabel(title)
        keyboardNavigation = { [weak self] in
            guard let self else { return false }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHand.install(on: self) { [weak self] in self?.isEnabled == true }
        pointerHover.install(on: self)
    }

    /// A disabled replacement keeps its resting face under the pointer.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// The replacement bar builds its actions in code.
    package required init?(coder: NSCoder) { nil }

    /// The native title and capsule padding determine the measured width.
    package var capsuleWidth: CGFloat { intrinsicContentSize.width }
}

/// A bar that takes the composer's place, size and glass when sending isn't possible ([C60]): it tells the composer's
/// surface how tall it is at a width.
@MainActor
package protocol ComposerReplacementBar: NSView {
    /// The bar's height at `width`: 44 pt for a one-line caption, 64 pt when it wraps.
    func barHeight(forWidth width: CGFloat) -> CGFloat
}

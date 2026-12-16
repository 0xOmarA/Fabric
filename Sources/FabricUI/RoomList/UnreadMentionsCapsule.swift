package import AppKit
package import FabricComponents
internal import FabricStrings
internal import FabricTextLayout

/// The unread mentions capsule with the app's design roles.
extension UnreadMentionsCapsule {
    /// Creates the shared capsule with the app's design roles and native keyboard button.
    package convenience init() {
        self.init(
            caption: L10n.listUnreadMentions(), font: FabricFont.font(.jumpPill), height: TranscriptOverlayMetrics.unreadHeight,
            button: UnreadMentionsCapsuleButton(),
            symbol: { FabricSymbol.image(SymbolUse($0 == .below ? .arrowDown : .arrowUp, 12, .semibold)) },
            spoken: { $0 == .below ? L10n.a11yUnreadMentionsBelow() : L10n.a11yUnreadMentionsAbove() },
            palette: { native, contrast in
                let appearance = DesignAppearance(native, contrast: contrast ? .increased : .standard)
                return (FabricColor.resolved(.listCountPill, in: appearance).color,
                        FabricColor.resolved(.listCountText, in: appearance).color)
            })
    }
}

/// The button over the "Unread mentions" capsule: it draws nothing of its own (the capsule's glass and lilac show
/// through), takes the click, the keyboard and VoiceOver, shows the pointing hand (`KeyStopButton`), and draws the
/// system's focus ring round the capsule's shape rather than round a rectangle. A borderless button with no title or
/// image draws nothing, unlike a transparent one, which also drops the ring. It acts on the first click from another
/// app: it only scrolls the list.
package final class UnreadMentionsCapsuleButton: KeyStopButton {
    /// A button the capsule sizes.
    package init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .exterior
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Nothing of the button's own: no bezel, title or highlight over the capsule.
    override package func draw(_ dirtyRect: NSRect) {}

    /// The ring's shape: the whole capsule.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The capsule's shape, which the system draws its focus ring round.
    override package func drawFocusRingMask() {
        UnreadMentionsCapsule.fillFocusMask(in: bounds)
    }
}

package import AppKit
package import FabricComponents
internal import FabricAPI
internal import FabricStrings

/// One link preview card under a message (DESIGN C42), Slack's unfurl drawn as the transcript's other cards are: the
/// `cardBackground` fill with a 1 pt `hairline` edge at `mediaRadius`, the site's name in bold `metaText`, the title in
/// `link`, the description in `bodyText`, and the page's image under the text or as a trailing thumbnail. Clicking the
/// card opens the link; the hide button shows in its top trailing corner while the pointer is over the card.
///
/// For VoiceOver and every assistive application the card is one link element among the message's parts (the row view
/// lists it with the message's element as its parent, `TimelineRowCell`), named by its title, site and description,
/// with the role description "link preview"; pressing it opens the link as a click does. Its one child is the Hide
/// Preview button's cell, which works whether or not the pointer is over the card. A press acts after the assistive
/// application's call has answered, as the message's other parts do (`TimelineMessageElement.afterAnswering`).
package final class LinkPreviewCardView: MessageLinkPreview, PointerFollowing {
    /// Hide Preview.
    package let hideButton = HidePreviewButton()
    /// The card shown.
    package private(set) var card: LinkPreviewCard?
    /// Its geometry.
    private var layoutShown: LinkPreviewCardLayout?
    /// Changes whenever the displayed preview is replaced or cleared.
    private var generation: UInt64 = 0
    /// Whether the card shows its hover: the pointer is over it where a click would reach it.
    package private(set) var hovering = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// Opens the card's link.
    package var onOpen: () -> Void = {}
    /// Opens the card's picture in the media viewer (C71); nil where the card has no picture to open, so a click on the
    /// image opens the link as the rest of the card does.
    package var onOpenPicture: (() -> Void)?
    /// Hides the card's preview.
    package var onHide: () -> Void = {}

    /// An empty card.
    package init(frame frameRect: NSRect = .zero) {
        super.init(
            frame: frameRect, radius: FabricMetric[.mediaRadius], hideControl: hideButton,
            hideSymbol: { FabricSymbol.image(SymbolUse(.xmarkCircleFill, 15)) })
        let cell = HidePreviewCell()
        hideButton.cell = cell
        hideButton.isBordered = false
        hideButton.title = ""
        hideButton.imagePosition = .imageOnly
        hideButton.image = nil
        hideButton.contentTintColor = FabricColor.color(.metaText)
        hideButton.target = self
        hideButton.action = #selector(hide(_:))
        hideButton.onFocus = { [weak self] focused in
            self?.hideFocused = focused
        }
        cell.press = { [weak self] in self?.afterAnswering { $0.onHide() } ?? false }
        hideButton.toolTip = L10n.linkPreviewHide()
        hideButton.setVoiceOverLabel(L10n.linkPreviewHide())
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityRoleDescription(L10n.linkPreviewRole())
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `card` with its geometry `layout`.
    package func show(_ card: LinkPreviewCard, layout: LinkPreviewCardLayout) {
        if self.card?.url != card.url {
            generation &+= 1
        }
        self.card = card
        layoutShown = layout
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = LinkPreviewInk(
                site: attributed(card.site, role: .linkPreviewSite, scale: layout.scale, colour: .metaText),
                title: card.title.map { attributed($0, role: .linkPreviewTitle, scale: layout.scale, colour: .link) },
                summary: card.summary.map { attributed($0, role: .linkPreviewDescription, scale: layout.scale, colour: .bodyText) },
                image: card.image?.image, fill: FabricColor.color(.cardBackground), edge: FabricColor.color(.hairline),
                skeleton: FabricColor.color(.skeleton))
            show(layout.geometry, ink: ink)
        }
        setAccessibilityLabel(card.accessibilityName)
        toolTip = card.url.text
        needsLayout = true
    }

    /// The attributed content uses exactly the card's measured type.
    private func attributed(_ text: String, role: TextRole, scale: TranscriptScale, colour: ColourRole) -> NSAttributedString {
        LinkPreviewCardLayout.type(role, scale: scale, lineLimit: 1).labelled(text, colour: FabricColor.color(colour))
    }

    /// The appearance changed: the texts take their colours again.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let card, let layoutShown {
            show(card, layout: layoutShown)
        }
    }

    /// Tracks the pointer for the hide button.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer came over the card: the hover look and the pointer's shape follow where it is.
    package override func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// Joined or left a window: only a part in a window can be under the pointer, and one taken out (its row scrolled
    /// off and set aside for reuse) gets no exit, so its look goes now (`ListPointerLight`).
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ListPointerLight.part(self, isShown: FormKit.window(of: self) != nil)
    }

    /// The pointer left the card: the hide button goes, and a hand the card set goes back to the arrow.
    package override func mouseExited(with event: NSEvent) {
        pointerIsAt(nil)
        pointerCursor.leave()
    }

    /// The pointer's shape over the card: the pointing hand where a click opens the link, as over a link.
    package let pointerCursor = PointerCursor()

    /// The shape for the pointer at `point` (window coordinates): the pointing hand over the card where a click would
    /// reach it and open the link (not over Hide Preview, nor under something lying over the card), the arrow elsewhere.
    package func cursor(at point: CGPoint) -> PointerShape {
        shape(at: point, reached: reaches(point))
    }

    /// Whether a click at `point` (window coordinates) would reach the card (`receivesClick(at:)`): the one answer per
    /// point that both the hover look and the pointer's shape follow, so the hand never shows where the look says no
    /// click lands, under the next message's hover bar, a jump pill or anything else lying over the card.
    private func reaches(_ point: CGPoint, given hit: WindowHit? = nil) -> Bool {
        bounds.contains(convert(point, from: nil)) && receivesClick(at: point, given: hit)
    }

    /// The pointer's shape at `point` given whether a click there `reached` the card: the hand, except over Hide Preview.
    private func shape(at point: CGPoint, reached: Bool) -> PointerShape {
        reached && !hideButton.frame.contains(convert(point, from: nil)) ? .pointingHand : .arrow
    }

    /// The pointer is at `point` (window coordinates): the card shows its hover (Hide Preview's symbol) and the hand
    /// only where a click would reach it, from one hit test.
    private func pointerIsAt(_ point: CGPoint) {
        let reached = reaches(point)
        setHovering(reached)
        pointerCursor.follow(shape(at: point, reached: reached))
    }

    /// The pointer is at `point` (window coordinates), or off the card, from its own tracking or after the rows moved
    /// under a still pointer (`ListPointerLight`): the hover look follows; the pointer's shape is the card's own
    /// tracking's to set. `hit` is the window's hit at `point` when the caller has it.
    package func pointerIsAt(_ point: CGPoint?, hit: WindowHit? = nil) {
        setHovering(point.map { reaches($0, given: hit) } ?? false)
    }

    /// The pointer came over the card: its shape follows.
    package override func cursorUpdate(with event: NSEvent) {
        pointerCursor.follow(cursor(at: event.locationInWindow))
    }

    /// The pointer moved over the card, onto or off Hide Preview or a part something else covers.
    package override func mouseMoved(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// Shows the hide button's symbol while the pointer is over the card; the button itself stays in place, so an
    /// assistive application can press it at any time (a control drawn at zero opacity reads as absent to it).
    package func setHovering(_ hovering: Bool) {
        guard hovering != self.hovering else {
            return
        }
        self.hovering = hovering
        showHideSymbol()
        if hovering {
            ListPointerLight.didLight(self)
        } else {
            ListPointerLight.didDim(self)
        }
    }

    /// Whether Hide Preview holds keyboard focus: a control that appears on hover also appears on keyboard focus (DESIGN
    /// 3.0), so a focused × is never invisible.
    package private(set) var hideFocused = false {
        didSet {
            if hideFocused != oldValue {
                showHideSymbol()
            }
        }
    }

    /// Hide Preview's symbol shows while the card is hovered or the button has keyboard focus.
    private func showHideSymbol() {
        updateHideControl(hovered: hovering, focused: hideFocused)
    }

    /// A click on the card acts on the first click from another app: the card is a link (the lead's list, 2026-11-13).
    /// A click on its picture does not: the click that only brings Fabric forward opens no viewer (C71).
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event else {
            return true
        }
        return !opensPicture(at: convert(event.locationInWindow, from: nil))
    }

    /// A click on the card, outside the hide button, opens the link; on its picture, the picture in the media viewer.
    package override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isActionable, bounds.contains(point), !hideButton.frame.contains(point) else {
            return
        }
        if opensPicture(at: point), let openPicture = onOpenPicture {
            openPicture()
            return
        }
        onOpen()
    }

    /// Whether a click at `point` (the card's coordinates) lands on a picture the card opens in the viewer.
    package func opensPicture(at point: NSPoint) -> Bool {
        onOpenPicture != nil && !picture.isHidden && picture.frame.contains(point)
    }

    /// The card takes the click itself rather than the row under it.
    package override func mouseDown(with event: NSEvent) {}

    /// A click anywhere on the card reaches the card, and on Hide Preview the button: never the card's labels or image.
    /// The timeline's table keeps a click whose view it does not take as a responder (a label that is neither editable
    /// nor selectable), so a click on the title or description would select the row and never open the link.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        return hit === hideButton || hit.isDescendant(of: hideButton) ? hit : self
    }

    /// The current preview still has active targets in the transcript.
    private var isActionable: Bool {
        card != nil && !isHiddenOrHasHiddenAncestor
    }

    /// VoiceOver opens the current link once the press has answered.
    package override func accessibilityPerformPress() -> Bool {
        afterAnswering { $0.onOpen() }
    }

    /// The picture remains a separate action while the preview is present.
    package override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard isActionable, onOpenPicture != nil else { return nil }
        let generation = generation
        return [
            NSAccessibilityCustomAction(name: L10n.actionOpenPicture()) { [weak self] in
                guard let self, self.generation == generation else { return false }
                return afterAnswering { $0.onOpenPicture?() }
            }
        ]
    }

    /// Hide Preview is available while the current card is present.
    package override func accessibilityChildren() -> [Any]? {
        guard isActionable else { return [] }
        let hide = VoiceOverGroup.element(of: hideButton)
        hide.setAccessibilityParent(self)
        return [hide]
    }

    /// The link's address, as a link element carries it.
    package override func accessibilityURL() -> URL? {
        card.flatMap { URL(string: $0.url.text) }
    }

    /// Forgets the card before the view shows another.
    package func clear() {
        generation &+= 1
        card = nil
        layoutShown = nil
        onOpen = {}
        onOpenPicture = nil
        onHide = {}
        clearPicture()
        setHovering(false)
    }

    /// Hide Preview rechecks the target after the current native request returns.
    @objc private func hide(_ sender: Any?) {
        _ = afterAnswering { $0.onHide() }
    }

    /// Discards a deferred action if its preview was hidden or replaced before AppKit answers.
    private func afterAnswering(_ action: @escaping @MainActor (LinkPreviewCardView) -> Void) -> Bool {
        guard isActionable else { return false }
        let generation = generation
        TimelineMessageElement.afterAnswering { [weak self] in
            guard let self, self.generation == generation, isActionable else { return }
            action(self)
        }
        return true
    }
}

/// The hide button's cell, the element an assistive application reads for the button (`VoiceOverGroup.element(of:)`):
/// its press does what a click does and says it went.
private final class HidePreviewCell: NSButtonCell {
    /// What a press does: the card's Hide Preview.
    var press: () -> Bool = { false }

    /// Hides the preview.
    override func accessibilityPerformPress() -> Bool {
        press()
    }
}

/// Hide Preview: a key stop that tells its card when it gains or loses keyboard focus, so the card shows its symbol
/// while it is focused as while the card is hovered.
package final class HidePreviewButton: KeyStopButton {
    /// Hears focus arriving (true) or leaving (false).
    package var onFocus: (Bool) -> Void = { _ in }

    /// Focus arrived.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocus(true)
        }
        return became
    }

    /// Focus left.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocus(false)
        }
        return resigned
    }
}

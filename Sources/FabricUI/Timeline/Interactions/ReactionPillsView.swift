package import AppKit
internal import FabricComponents
internal import FabricPlatform
package import FabricPresentation
internal import FabricStrings
package import Foundation

/// The reaction pills under a message (DESIGN.md C49, Slack's reactions row): one 24 pt capsule per key in the order the
/// keys first appeared, wrapping inside the text column, and Slack's Add Reaction pill after them whenever the row has
/// reactions and adding is not refused (`owner/01`, `messages/030`: it shows at rest, not only on hover).
///
/// Others' pills draw in `reactionFill` with a `reactionEdge`; the account's own in `ownReactionFill` with an
/// `ownReactionEdge` outline (the Differentiate Without Color cue); a pill whose only change in flight is the account's
/// draws at 60 percent. A pill is a button only where the gating allows (`ReactionGating.pillIsButton`); otherwise it is
/// display.
package final class ReactionPillsView: NSView {
    /// Where a chosen pill's key goes.
    package var onToggle: (String) -> Void = { _ in }
    /// Where the Add Reaction pill's press goes, with the pill to anchor the picker to.
    package var onAdd: (NSView) -> Void = { _ in }
    /// Where a pill's View Reactions goes (its Accessibility action): the list of everyone who reacted (owner report R3).
    package var onViewReactions: () -> Void = {}
    /// Where a pill's or the Add Reaction pill's hover card goes: shown over the view, or withdrawn (nil).
    package var onHoverCard: @MainActor (HoverCardContent?, NSView) -> Void = HoverCards.immediate {
        didSet {
            giveHoverCard()
        }
    }
    /// The pills shown, in order.
    private(set) var pills: [ReactionPill] = []
    /// The passive surface that places the measured pills.
    private lazy var strip: MessageReactionStripView = {
        let view = MessageReactionStripView(frame: bounds)
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        return view
    }()
    /// The Add Reaction pill.
    private lazy var addPill: AddReactionPill = {
        let button = AddReactionPill()
        button.isHidden = true
        button.target = self
        button.action = #selector(addPressed(_:))
        strip.addSubview(button)
        return button
    }()
    /// The reactions shown.
    private var reactions: [ReactionItem] = []
    /// The gating shown.
    private var gating = ReactionGating(adding: .unknown, takingBack: .unknown)
    /// The locale the tooltips join their names in.
    private var locale = Locale.autoupdatingCurrent

    /// An empty line.
    package init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Pills are framed from the top.
    override package var isFlipped: Bool {
        true
    }

    /// The keys shown, in order (tests read them back).
    package var shownKeys: [String] {
        pills.map(\.reaction.key)
    }

    /// The strip spans the transcript. The popover belongs to the visible reactions inside it,
    /// excluding the Add button, which can appear or disappear during a hover.
    package var reactionsRect: CGRect {
        var rect = CGRect.null
        for pill in pills where !pill.isHidden && !pill.bounds.isEmpty {
            rect = rect.union(convert(pill.bounds, from: pill))
        }
        return rect.isNull ? bounds : rect
    }

    /// What resting the pointer at `point` (this view's coordinates) shows: the words of the hover card of the pill under it.
    package func toolTip(at point: CGPoint) -> String? {
        guard !pills.isEmpty else { return nil }
        let location = strip.convert(point, from: self)
        return pills.first { $0.frame.contains(location) }?.toolTip
    }

    /// Whether `point` (window coordinates) is on a reaction pill, where a secondary click opens no menu as in Slack.
    package func hasPill(atWindowPoint point: CGPoint) -> Bool {
        guard !isHidden, !pills.isEmpty else { return false }
        let location = strip.convert(point, from: nil)
        return pills.contains { !$0.isHidden && $0.frame.contains(location) }
    }

    /// Whether the Add Reaction pill shows.
    package var showsAddPill: Bool {
        !pills.isEmpty && !addPill.isHidden
    }

    /// The pills and the Add Reaction pill while they show: the row's parts with a hover look and a card of their own
    /// (`ListPointerLight`).
    package var pointerParts: [any PointerFollowing] {
        isHidden ? [] : pills.map { $0 as any PointerFollowing } + (showsAddPill ? [addPill] : [])
    }

    /// The Add Reaction pill (tests hover it).
    package var addReactionPill: NSButton {
        addPill
    }

    /// The pills' buttons (the row's accessibility children).
    package var buttons: [NSView] {
        pills.filter(\.isEnabled) + (showsAddPill ? [addPill] : [])
    }

    /// Updates pills by key while any new or newly owned capsule awaits measured placement.
    package func show(
        _ reactions: [ReactionItem], gating: ReactionGating, hovering: Bool, locale: Locale = .autoupdatingCurrent, motion: MotionSetting? = nil
    ) {
        // Most transcript rows never have a reaction. Skip the native controls and
        // the empty update, but still clear a previously populated strip on reuse.
        guard !reactions.isEmpty || !self.reactions.isEmpty else { return }
        if reactions != self.reactions || gating != self.gating || locale != self.locale {
            self.reactions = reactions
            self.gating = gating
            self.locale = locale
            var previous: [String: ReactionPill] = [:]
            for pill in pills {
                previous[pill.reaction.key] = pill
            }
            let updated = reactions.map { reaction -> ReactionPill in
                if let pill = previous.removeValue(forKey: reaction.key) {
                    pill.update(reaction: reaction, gating: gating, locale: locale, motion: motion)
                    return pill
                }
                let pill = ReactionPill(reaction: reaction, gating: gating, locale: locale)
                pill.target = self
                pill.action = #selector(pillPressed(_:))
                pill.onViewReactions = { [weak self] in self?.onViewReactions() }
                pill.hoverCard = onHoverCard
                pill.motionAtPlacement = motion
                strip.addSubview(pill, positioned: .below, relativeTo: addPill)
                return pill
            }
            let identities = Set(updated.map(ObjectIdentifier.init))
            for pill in pills where !identities.contains(ObjectIdentifier(pill)) {
                pill.removeFromSuperview()
            }
            pills = updated
        }
        addPill.isHidden = Self.addPillHidden(reactions: reactions, gating: gating)
        addPill.isEnabled = gating.adding == .allowed
        addPill.hoverCard = onHoverCard
    }

    /// Releases the old message's native controls before the row is reused.
    func reset() {
        show([], gating: gating, hovering: false)
    }

    /// Gives every pill and the Add Reaction pill where their hover cards go.
    private func giveHoverCard() {
        guard !pills.isEmpty else { return }
        addPill.hoverCard = onHoverCard
        for shown in pills {
            shown.hoverCard = onHoverCard
        }
    }

    /// Whether the Add Reaction pill hides: under no reactions, or where adding is refused.
    static func addPillHidden(reactions: [ReactionItem], gating: ReactionGating) -> Bool {
        reactions.isEmpty || gating.adding == .denied
    }

    /// The pointer entered or left the row; the Add Reaction pill stays as the reactions and gating decide.
    package func showAddPill(_ hovering: Bool) {
        guard !pills.isEmpty else { return }
        addPill.isHidden = Self.addPillHidden(reactions: reactions, gating: gating)
    }

    /// Places the controls from the layout used to reserve their row's height.
    func place(_ layout: ReactionLayout) {
        guard !pills.isEmpty else { return }
        strip.frame = bounds
        strip.arrange(pills, add: addPill, layout: layout, direction: userInterfaceLayoutDirection)
        for (pill, measured) in zip(pills, layout.pills) {
            pill.showGeometry(measured)
        }
    }

    /// A pill was pressed.
    @objc private func pillPressed(_ sender: ReactionPill) {
        guard pills.contains(where: { $0 === sender }) else { return }
        onToggle(sender.reaction.key)
    }

    /// The Add Reaction pill was pressed.
    @objc private func addPressed(_ sender: NSView) {
        onAdd(sender)
    }
}

/// One reaction's capsule. While the pointer rests on it (`ListPointerLight`: one lit part in the window, decided
/// again after every scroll) it shows Slack's hover look, a 1 pt `reactionHoverEdge` round an others' pill and a wider
/// `ownReactionEdge` round the account's own, and asks for Slack's dark hover card with the emoji and who reacted
/// (`HoverCard`). AppKit never registers a second tooltip. Its getter supplies the spoken version of the card.
/// A hover never sends, marks or opens anything.
final class ReactionPill: NSControl, PointerFollowing, SuiteNontrackingPress, OwnsHoverCard {
    /// The reaction.
    private(set) var reaction: ReactionItem
    /// What the hover card says over it.
    private(set) var card: HoverCardContent
    /// The native tooltip and accessibility help use spoken emoji names, including skin tones.
    private var spokenWords = ""
    /// The measured placement starts any pending change animation.
    var motionAtPlacement: MotionSetting?
    /// Whether the transcript pointer reaches this pill.
    private(set) var isHovered = false
    /// The measured face. The control takes its clicks and speaks for it.
    private let face: ReactionPillView
    /// Tracks the native press until it is released.
    private var click = ClickRelease()
    /// The hover's tracking area.
    private var tracking: NSTrackingArea?
    /// Opens the list of everyone who reacted, from the pill's Accessibility action.
    var onViewReactions: () -> Void = {}
    /// Asks for its hover card, or withdraws it (nil): the row's handler shows it after the tooltip delay.
    var hoverCard: @MainActor (HoverCardContent?, NSView) -> Void = HoverCards.immediate

    /// A pill of `reaction` under `gating`, its card's names joined as `locale` joins a list; a display pill takes no
    /// clicks.
    init(reaction: ReactionItem, gating: ReactionGating, locale: Locale) {
        self.reaction = reaction
        card = HoverCardContent.of(reaction, gating: gating, locale: locale)
        let own = reaction.own != .none
        face = ReactionPillView(selected: own, palette: Self.palette(selected: own))
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(face)
        setAccessibilityElement(true)
        update(reaction: reaction, gating: gating, locale: locale, motion: nil)
    }

    /// Changes the visible and accessible state without discarding the native pill or hit target.
    func update(reaction: ReactionItem, gating: ReactionGating, locale: Locale, motion: MotionSetting?) {
        let nextCard = HoverCardContent.of(reaction, gating: gating, locale: locale)
        let isButton = gating.pillIsButton(reaction)
        if card != nextCard || self.reaction != reaction || isEnabled != isButton {
            // A new reaction count is not a pointer exit. Keep the existing hover (and any elapsed
            // tooltip delay), but invalidate a press whose meaning might have changed under it.
            click.press(inside: false)
            face.pressed = false
        }
        let own = reaction.own != .none
        if self.reaction.own == .none && own {
            motionAtPlacement = motionAtPlacement ?? motion
        }
        self.reaction = reaction
        card = nextCard
        face.showState(selected: own, palette: Self.palette(selected: own))
        isEnabled = isButton
        setAccessibilityRole(isButton ? .button : .staticText)
        setVoiceOverLabel(L10n.a11yReaction(reaction: EmojiNames.reaction(reaction.key), count: Int(clamping: reaction.count)))
        setAccessibilitySelected(own)
        spokenWords = Self.tooltip(of: reaction, gating: gating, locale: locale)
        setAccessibilityHelp(own && isButton ? L10n.a11yRemovesYourReaction() : spokenWords)
    }

    /// Resolves the design palette from selection and the current pointer state.
    private static func palette(selected: Bool) -> (Bool) -> ReactionPillPalette {
        { hovered in
            let edge: ColourRole = selected ? .ownReactionEdge : (hovered ? .reactionHoverEdge : .reactionEdge)
            // Slack's pill of others empties while hovered, leaving its ring.
            let fill = selected ? FabricColor.color(.ownReactionFill) : (hovered ? .clear : FabricColor.color(.reactionFill))
            return ReactionPillPalette(
                fill: fill, edge: FabricColor.color(edge),
                count: FabricColor.color(selected ? .reactionCountOwn : .reactionCountOther))
        }
    }

    /// Applies the measured label positions inside the capsule's native hit area.
    func showGeometry(_ geometry: ReactionLayout.Pill) {
        face.frame = bounds
        face.show(geometry)
        if isHovered { HoverCard.shared.updateContent(card, for: self) }
        guard let motion = motionAtPlacement else { return }
        motionAtPlacement = nil
        guard FormKit.window(of: self) != nil, !visibleRect.isEmpty else { return }
        face.animateChange(seconds: MotionToken.reactionAdd.seconds, reduceMotion: motion == .reduced)
    }

    /// Presentation-only animation used for a new or newly owned reaction.
    var animationKeys: [String] { face.layer?.animationKeys() ?? [] }

    /// The measured face paints the control.
    override func draw(_ dirtyRect: NSRect) {}

    /// Shows local feedback while a permitted pointer press is held.
    override func mouseDown(with event: NSEvent) {
        hoverCard(nil, self)
        click.press(inside: isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)))
        face.pressed = click.pressed
    }

    /// Leaving the capsule cancels this press even if the pointer later returns.
    override func mouseDragged(with event: NSEvent) {
        if !isEnabled || !bounds.contains(convert(event.locationInWindow, from: nil)) {
            click.press(inside: false)
        }
        face.pressed = click.pressed
    }

    /// The shared reaction changes only on the release of a permitted press inside the capsule.
    override func mouseUp(with event: NSEvent) {
        face.pressed = false
        let inside = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
        if click.release(inside: inside) {
            _ = accessibilityPerformPress()
        }
    }

    /// VoiceOver can toggle the same enabled reaction.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        hoverCard(nil, self)
        return sendAction(action, to: target)
    }

    /// View Reactions, the pill's action for VoiceOver and every assistive application: the list of everyone who reacted,
    /// what the hover card shows the pointer, without a pointer (owner report R3).
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: L10n.actionViewReactions()) { [weak self] in
                guard let self else {
                    return false
                }
                let open = onViewReactions
                // After the assistive application's call has answered, as the row's own actions do: the popover changes
                // the window while that call waits (`TimelineMessageElement.afterAnswering`).
                TimelineMessageElement.afterAnswering { open() }
                return true
            }
        ]
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The card's words, which AppKit's tooltip would have said; setting it registers nothing with AppKit.
    override var toolTip: String? {
        get { spokenWords }
        set {}
    }

    /// The pointer is at `point` (window coordinates), or off the pill: the look and the card follow, lit only where the
    /// point lies on the pill and the window's hit test reaches it.
    func pointerIsAt(_ point: CGPoint?, hit: WindowHit? = nil) {
        let lit: Bool
        if let point, !isHiddenOrHasHiddenAncestor, FormKit.window(of: self) != nil {
            lit = bounds.contains(convert(point, from: nil)) && receivesClick(at: point, given: hit)
        } else {
            lit = false
        }
        guard lit != isHovered else {
            return
        }
        isHovered = lit
        face.hovered = lit
        HoverWork.lookChanges += 1
        if lit {
            ListPointerLight.didLight(self)
            hoverCard(card, self)
        } else {
            ListPointerLight.didDim(self)
            hoverCard(nil, self)
        }
    }

    /// Tracks the pointer for its hover.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer came over it.
    override func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer moved over it.
    override func mouseMoved(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer left it.
    override func mouseExited(with event: NSEvent) {
        pointerIsAt(nil)
    }

    /// Joined or left a window: a pill taken out (its row reused, its pills rebuilt) gets no exit, so its look and its
    /// card go now.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let shown = FormKit.window(of: self) != nil
        if !shown {
            motionAtPlacement = nil
            face.clearAnimation()
            click.press(inside: false)
            face.pressed = false
        }
        ListPointerLight.part(self, isShown: shown)
    }

    /// The pill's words (C49): who reacted with the reaction and, on the account's own pill, a second line: how to take
    /// it back where it may, or that it cannot be taken back in this conversation.
    static func tooltip(of reaction: ReactionItem, gating: ReactionGating, locale: Locale) -> String {
        HoverCardContent.of(reaction, gating: gating, locale: locale, spoken: true).words
    }
}

/// The pill that opens the reaction picker. While the pointer rests on it, it shows Slack's hover look (no fill, a
/// `reactionHoverEdge` ring, the face filled in light, the symbol brightened) and Slack's dark tip "Add reaction…" (`HoverCard`); AppKit's own
/// tooltip is not set, so two never show.
final class AddReactionPill: KeyStopButton, PointerFollowing, OwnsHoverCard {
    /// Whether the pointer is on it now.
    private(set) var isHovered = false
    /// Asks for its tip, or withdraws it (nil): the row's handler shows it after the tooltip delay.
    var hoverCard: @MainActor (HoverCardContent?, NSView) -> Void = HoverCards.immediate
    /// The hover's tracking area.
    private var tracking: NSTrackingArea?

    /// A borderless pill with Slack's smiling face and plus (`messages/030`).
    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = SlackComposerGlyph.reactionAddPill.image(side: HoverBarMetrics.slackGlyph)
        /* Disabled only while the room's rules are not read yet (adding refused hides it): it keeps its look and takes a
         press once they are, rather than drawing dimmed until then and brightening a few frames after its row showed
         (a search result's conversation, 2026-12-05). */
        (cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        setVoiceOverLabel(L10n.actionsAddReaction())
        /* The cell is what VoiceOver reads, an element of its own now that the pill shows at rest, and the custom symbol
         gives it no description to fall back to. */
        cell?.setAccessibilityLabel(L10n.actionsAddReaction())
        wantsLayer = true
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The control's name, which a symbol-only control's tooltip starts with; setting it registers nothing with AppKit,
    /// whose tooltip would show beside the card.
    override var toolTip: String? {
        get { L10n.actionsAddReaction() }
        set {}
    }

    /// What the hover card says over it.
    var card: HoverCardContent {
        .tip(L10n.actionsAddReactionTip())
    }

    /// The pointer is at `point` (window coordinates), or off the pill: the look and the tip follow.
    func pointerIsAt(_ point: CGPoint?, hit: WindowHit? = nil) {
        let lit: Bool
        if let point, isEnabled, !isHiddenOrHasHiddenAncestor, FormKit.window(of: self) != nil {
            lit = bounds.contains(convert(point, from: nil)) && receivesClick(at: point, given: hit)
        } else {
            lit = false
        }
        guard lit != isHovered else {
            return
        }
        isHovered = lit
        HoverWork.lookChanges += 1
        needsDisplay = true
        if lit {
            ListPointerLight.didLight(self)
            hoverCard(card, self)
        } else {
            ListPointerLight.didDim(self)
            hoverCard(nil, self)
        }
    }

    /// Tracks the pointer for its hover, beside the hand's own area.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer came over it.
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer moved over it.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer left it.
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerIsAt(nil)
    }

    /// A press opens the picker; the tip goes with it.
    override func mouseDown(with event: NSEvent) {
        hoverCard(nil, self)
        super.mouseDown(with: event)
    }

    /// Joined or left a window: its look and its tip go when it leaves.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ListPointerLight.part(self, isShown: FormKit.window(of: self) != nil)
    }

    /// Hidden (no reactions, adding refused): its look and its tip go.
    override var isHidden: Bool {
        didSet {
            if isHidden {
                pointerIsAt(nil)
            }
        }
    }

    /// The capsule behind the symbol, swapped for a ring while the pointer is on it.
    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            ReactionPillFace.drawAddBackground(in: bounds, fill: .clear, edge: FabricColor.color(.reactionHoverEdge))
        } else {
            ReactionPillFace.drawAddBackground(in: bounds, fill: FabricColor.color(.reactionFill))
        }
        let faceFill = FabricColor.color(.addReactionFaceHover)
        if isHovered, faceFill.alphaComponent > 0 {
            let side = HoverBarMetrics.slackGlyph
            let face = InteractionInk.tinted(SlackComposerGlyph.reactionAddPillFace.image(side: side), faceFill)
            face.draw(
                in: NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side), from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        contentTintColor = FabricColor.color(isHovered ? .iconButtonGlyphHover : .addReactionGlyph)
        super.draw(dirtyRect)
    }
}

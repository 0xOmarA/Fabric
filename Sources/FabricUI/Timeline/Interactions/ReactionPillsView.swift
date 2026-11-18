package import AppKit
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
    /// The Add Reaction pill.
    private let addPill = AddReactionPill()
    /// The reactions shown.
    private var reactions: [ReactionItem] = []
    /// The gating shown.
    private var gating = ReactionGating(adding: .unknown, takingBack: .unknown)
    /// The locale the tooltips join their names in.
    private var locale = Locale.autoupdatingCurrent

    /// An empty line.
    package init() {
        super.init(frame: .zero)
        addSubview(addPill)
        addPill.isHidden = true
        addPill.target = self
        addPill.action = #selector(addPressed(_:))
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

    /// What resting the pointer at `point` (this view's coordinates) shows: the words of the hover card of the pill under it.
    package func toolTip(at point: CGPoint) -> String? {
        pills.first { $0.frame.contains(point) }?.toolTip
    }

    /// Whether the Add Reaction pill shows.
    package var showsAddPill: Bool {
        !addPill.isHidden
    }

    /// The pills and the Add Reaction pill while they show: the row's parts with a hover look and a card of their own
    /// (`ListPointerLight`).
    package var pointerParts: [any PointerFollowing] {
        isHidden ? [] : pills.map { $0 as any PointerFollowing } + (addPill.isHidden ? [] : [addPill])
    }

    /// The Add Reaction pill (tests hover it).
    package var addReactionPill: NSButton {
        addPill
    }

    /// The pills' buttons (the row's accessibility children).
    package var buttons: [NSView] {
        pills.filter(\.isEnabled) + (addPill.isHidden ? [] : [addPill])
    }

    /// Shows `reactions` under `gating`, their tooltips' names joined as `locale` joins a list; `hovering` shows the Add
    /// Reaction pill where adding is allowed. A change of the reactions, their reactors' names included, rebuilds the
    /// pills, so a tooltip on screen follows a name change and a reactor added or removed.
    package func show(_ reactions: [ReactionItem], gating: ReactionGating, hovering: Bool, locale: Locale = .autoupdatingCurrent) {
        if reactions != self.reactions || gating != self.gating || locale != self.locale {
            self.reactions = reactions
            self.gating = gating
            self.locale = locale
            for pill in pills {
                pill.removeFromSuperview()
            }
            pills = reactions.map { reaction in
                let pill = ReactionPill(reaction: reaction, gating: gating, locale: locale)
                pill.target = self
                pill.action = #selector(pillPressed(_:))
                pill.onViewReactions = { [weak self] in self?.onViewReactions() }
                pill.hoverCard = onHoverCard
                addSubview(pill, positioned: .below, relativeTo: addPill)
                return pill
            }
            needsLayout = true
        }
        addPill.isHidden = Self.addPillHidden(reactions: reactions, gating: gating)
        addPill.isEnabled = gating.adding == .allowed
    }

    /// Gives every pill and the Add Reaction pill where their hover cards go.
    private func giveHoverCard() {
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
        addPill.isHidden = Self.addPillHidden(reactions: reactions, gating: gating)
    }

    /// Frames the pills from `RowInteractionsLayout`, from the leading edge: the first pill at the right in a
    /// right-to-left language.
    override package func layout() {
        super.layout()
        let mirror = LayoutMirror(self)
        let frames = RowInteractionsLayout.pillFrames(of: reactions, textWidth: bounds.width).map { mirror($0) }
        for (pill, frame) in zip(pills, frames) {
            pill.frame = frame
        }
        if let last = frames.last {
            addPill.frame = last
        }
    }

    /// A pill was pressed.
    @objc private func pillPressed(_ sender: ReactionPill) {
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
/// (`HoverCard`). AppKit's own tooltip is not set: the card says the same words (`toolTip` answers them), so two never
/// show. A hover never sends, marks or opens anything.
final class ReactionPill: NSControl, PointerFollowing {
    /// The reaction.
    let reaction: ReactionItem
    /// What the hover card says over it.
    let card: HoverCardContent
    /// Whether the pointer is on it now.
    private(set) var isHovered = false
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
        super.init(frame: .zero)
        let isButton = gating.pillIsButton(reaction)
        isEnabled = isButton
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(isButton ? .button : .staticText)
        // "Party Popper, 3, selected" (C49): VoiceOver adds "selected" for the account's own pill.
        setVoiceOverLabel(L10n.a11yReaction(reaction: EmojiNames.reaction(reaction.key), count: Int(clamping: reaction.count)))
        setAccessibilitySelected(reaction.own != .none)
        setAccessibilityHelp(reaction.own != .none && isButton ? L10n.a11yRemovesYourReaction() : card.words)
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
        get { card.words }
        set {}
    }

    /// Drawn from the top.
    override var isFlipped: Bool {
        true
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
        ListPointerLight.part(self, isShown: FormKit.window(of: self) != nil)
    }

    /// The capsule, the emoji and the count; the hover look's edge while the pointer is on it.
    override func draw(_ dirtyRect: NSRect) {
        let own = reaction.own != .none
        let pending: Bool =
            if case .sending = reaction.own { true } else { false }
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        defer { context?.restoreGState() }
        context?.setAlpha(pending ? 0.6 : 1)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2 - 0.5, yRadius: bounds.height / 2 - 0.5)
        FabricColor.color(own ? .ownReactionFill : .reactionFill).setFill()
        shape.fill()
        // `reactionEdge` is "none" in light and dark (Slack's pills have no edge), which resolves to clear; hovered, an
        // others' pill shows Slack's grey edge and the own pill a wider blue one.
        let edge: ColourRole = own ? .ownReactionEdge : (isHovered ? .reactionHoverEdge : .reactionEdge)
        FabricColor.color(edge).setStroke()
        shape.lineWidth = own && isHovered ? 1.5 : 1
        shape.stroke()
        let emojiFont = FabricFont.font(.reactionEmoji)
        let countFont = FabricFont.font(.reactionCountLabel)
        let emoji = NSAttributedString(string: reaction.key, attributes: [.font: emojiFont])
        let countColour = FabricColor.color(own ? .reactionCountOwn : .reactionCountOther)
        let count = NSAttributedString(string: RowInteractionsLayout.countText(reaction.count), attributes: [.font: countFont, .foregroundColor: countColour])
        let emojiSize = emoji.size()
        let countSize = count.size()
        var x = RowInteractionsLayout.pillPadding
        emoji.draw(at: CGPoint(x: x, y: (bounds.height - emojiSize.height) / 2))
        x += emojiSize.width + RowInteractionsLayout.pillInnerGap
        count.draw(at: CGPoint(x: x, y: (bounds.height - countSize.height) / 2))
    }

    /// A click toggles the reaction when the pill is a button; the card goes with the click.
    override func mouseDown(with event: NSEvent) {
        hoverCard(nil, self)
        guard isEnabled else {
            return
        }
        sendAction(action, to: target)
    }

    /// VoiceOver's press.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else {
            return false
        }
        return sendAction(action, to: target)
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The pill's words (C49): who reacted with the reaction and, on the account's own pill, a second line: how to take
    /// it back where it may, or that it cannot be taken back in this conversation.
    static func tooltip(of reaction: ReactionItem, gating: ReactionGating, locale: Locale) -> String {
        HoverCardContent.of(reaction, gating: gating, locale: locale).words
    }
}

/// The pill that opens the reaction picker. While the pointer rests on it, it shows Slack's hover look (the
/// `addReactionHoverFill` fill, the symbol in `bodyText`) and Slack's dark tip "Add reaction…" (`HoverCard`); AppKit's own
/// tooltip is not set, so two never show.
final class AddReactionPill: KeyStopButton, PointerFollowing {
    /// Whether the pointer is on it now.
    private(set) var isHovered = false
    /// Asks for its tip, or withdraws it (nil): the row's handler shows it after the tooltip delay.
    var hoverCard: @MainActor (HoverCardContent?, NSView) -> Void = HoverCards.immediate
    /// The hover's tracking area.
    private var tracking: NSTrackingArea?

    /// A borderless pill with the custom smiling face and plus in body ink, as Slack's (`messages/030`).
    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = FabricSymbol.image(SymbolUse(.fabricFaceSmilingBadgePlus, 16))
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

    /// The capsule behind the symbol, darker while the pointer is on it.
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2 - 0.5, yRadius: bounds.height / 2 - 0.5)
        FabricColor.color(isHovered ? .addReactionHoverFill : .reactionFill).setFill()
        shape.fill()
        contentTintColor = FabricColor.color(.bodyText)
        super.draw(dirtyRect)
    }
}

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

    /// What resting the pointer at `point` (this view's coordinates) shows: the tooltip of the pill under it.
    package func toolTip(at point: CGPoint) -> String? {
        pills.first { $0.frame.contains(point) }?.toolTip
    }

    /// Whether the Add Reaction pill shows.
    package var showsAddPill: Bool {
        !addPill.isHidden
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
                addSubview(pill, positioned: .below, relativeTo: addPill)
                return pill
            }
            needsLayout = true
        }
        addPill.isHidden = Self.addPillHidden(reactions: reactions, gating: gating)
        addPill.isEnabled = gating.adding == .allowed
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

/// One reaction's capsule.
final class ReactionPill: NSControl {
    /// The reaction.
    let reaction: ReactionItem

    /// A pill of `reaction` under `gating`, its tooltip's names joined as `locale` joins a list; a display pill takes no
    /// clicks.
    init(reaction: ReactionItem, gating: ReactionGating, locale: Locale) {
        self.reaction = reaction
        super.init(frame: .zero)
        let isButton = gating.pillIsButton(reaction)
        isEnabled = isButton
        wantsLayer = true
        let tooltip = Self.tooltip(of: reaction, gating: gating, locale: locale)
        toolTip = tooltip
        setAccessibilityElement(true)
        setAccessibilityRole(isButton ? .button : .staticText)
        // "Party Popper, 3, selected" (C49): VoiceOver adds "selected" for the account's own pill.
        setVoiceOverLabel(L10n.a11yReaction(reaction: EmojiNames.reaction(reaction.key), count: Int(clamping: reaction.count)))
        setAccessibilitySelected(reaction.own != .none)
        setAccessibilityHelp(reaction.own != .none && isButton ? L10n.a11yRemovesYourReaction() : tooltip)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override var isFlipped: Bool {
        true
    }

    /// The capsule, the emoji and the count.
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
        // `reactionEdge` is "none" in light and dark (Slack's pills have no edge), which resolves to clear.
        FabricColor.color(own ? .ownReactionEdge : .reactionEdge).setStroke()
        shape.lineWidth = 1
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

    /// A click toggles the reaction when the pill is a button.
    override func mouseDown(with event: NSEvent) {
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

    /// The pill's tooltip (C49): who reacted with the reaction and, on the account's own pill, a second line: how to
    /// take it back where it may, or that it cannot be taken back in this conversation.
    static func tooltip(of reaction: ReactionItem, gating: ReactionGating, locale: Locale) -> String {
        let reacted = ReactionWords.whoReacted(reaction, locale: locale)
        let second: String? =
            switch reaction.own {
            case .none: nil
            case .sending: L10n.actionsClickToRemove()
            case .reacted:
                switch gating.takingBack {
                case .allowed: L10n.actionsClickToRemove()
                case .denied: L10n.actionsCantRemoveReactions()
                case .unknown: nil
                }
            }
        return second.map { reacted + "\n" + $0 } ?? reacted
    }
}

/// The pill that opens the reaction picker.
final class AddReactionPill: KeyStopButton {
    /// A borderless pill with the custom smiling face and plus in body ink, as Slack's (`messages/030`).
    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = FabricSymbol.image(SymbolUse(.fabricFaceSmilingBadgePlus, 16))
        toolTip = L10n.actionsAddReaction()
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

    /// The capsule behind the symbol.
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2 - 0.5, yRadius: bounds.height / 2 - 0.5)
        FabricColor.color(.reactionFill).setFill()
        shape.fill()
        contentTintColor = FabricColor.color(.bodyText)
        super.draw(dirtyRect)
    }
}

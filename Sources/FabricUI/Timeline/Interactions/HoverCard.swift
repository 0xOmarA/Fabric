package import AppKit
package import FabricComponents
package import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout
package import Foundation

/// The policy supplies localized copy to the shared reaction and tip card.
package typealias HoverCardContent = MessageHoverCardContent

/// The hover card of a reaction pill.
extension MessageHoverCardContent {
    /// The card of `reaction` under `gating`, its names joined as `locale` joins a list: VoiceOver's sentence
    /// (`ReactionWords`) with the reaction called by its `:name:`, as Slack's card calls it.
    package static func of(_ reaction: ReactionItem, gating: ReactionGating, locale: Locale, spoken: Bool = false) -> HoverCardContent {
        let note: String? =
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
        // Slack's card names an emoji by its `:name:`, where VoiceOver says its name.
        let name = spoken ? nil : EmojiTable.entry(for: reaction.key)?.shortcode
        let sentence = ReactionWords.whoReacted(reaction, locale: locale, name: name)
        let names = ReactionWords.namesPart(of: reaction, locale: locale)
        let you = L10n.actionsReactorYou()
        // Slack sets "(click to remove)" right after the account's own name rather than on a line of its own.
        if note == L10n.actionsClickToRemove(), let names, names.hasPrefix(you), let range = sentence.range(of: names) {
            let aside = you + " " + L10n.actionsClickToRemoveAside()
            let named = aside + names.dropFirst(you.count)
            return .reaction(emoji: reaction.key, sentence: sentence.replacingCharacters(in: range, with: named), names: named, note: nil)
        }
        return .reaction(emoji: reaction.key, sentence: sentence, names: names, note: note)
    }
}

/// Where a tooltip card stands beside its control, as Slack places its `c-tooltip__tip`: centred above or under it,
/// after it, or above it from its leading edge; `distance` more than Slack's usual 8 pt between them.
nonisolated package struct TooltipPlacement: Sendable, Equatable {
    /// The side of the control the card is on.
    package enum Side: Sendable, Equatable {
        /// Centred above, the pointer down (`c-tooltip__tip--top`).
        case above
        /// Centred under, the pointer up (`--bottom`).
        case below
        /// After the trailing edge, centred on it, the pointer towards it (`--right`).
        case after
        /// Above, its leading edge on the control's, the pointer over the control's middle (`--top-left`).
        case aboveLeading
        /// Under, its trailing edge on the control's, the pointer under the control's middle (`--bottom-right`).
        case belowTrailing
    }

    /// The side.
    package var side: Side
    /// Extra room between the control and the card.
    package var distance: CGFloat
    /// The least room the card keeps from the window's edge, when it differs from the usual.
    package var edgeRoom: CGFloat?

    /// A placement on `side`, `distance` further out than Slack's usual gap.
    package init(_ side: Side, distance: CGFloat = 0, edgeRoom: CGFloat? = nil) {
        self.side = side
        self.distance = distance
        self.edgeRoom = edgeRoom
    }

    /// Centred above.
    package static let above = TooltipPlacement(.above)
    /// Centred under.
    package static let below = TooltipPlacement(.below)
    /// After the trailing edge.
    package static let after = TooltipPlacement(.after)
    /// Above from the leading edge.
    package static let aboveLeading = TooltipPlacement(.aboveLeading)
    /// Under, from the trailing edge.
    package static let belowTrailing = TooltipPlacement(.belowTrailing)
}

/// The one tooltip card of the app (Slack's `c-tooltip__tip`): a part the pointer rests on asks for it (`request`), and
/// it shows once the tooltip delay has passed (`showPending`), beside the part as its placement says (flipped where the
/// screen has no room), in a borderless child panel of the part's window that never takes a click, the keyboard or focus,
/// so a hover never acts and never moves anything. It fades in as Slack's does and hides at once. It shows only over the
/// key window and hides with the app. The part withdraws it when the pointer leaves, a scroll moves the part away, a click
/// lands on it or it leaves its window. At most one card shows, for one part.
@MainActor
package final class HoverCard {
    /// The card of the app.
    package static let shared = HoverCard()

    /// The part the card is for, shown or waiting.
    package private(set) weak var owner: NSView?
    /// What it shows, or will once the delay passes.
    package private(set) var content: HoverCardContent?
    /// Where it shows.
    package private(set) var placement = TooltipPlacement.above
    /// Whether it shows now.
    package private(set) var isShown = false
    /// Which request waits for its delay, if one does: a later request or a withdrawal makes an earlier delay's end
    /// show nothing.
    package private(set) var waiting: UInt64?
    /// The number of the last request.
    private var requests: UInt64 = 0
    /// The panel, made on first show.
    private var panel: HoverCardPanel?
    /// The window the panel is a child of while shown.
    private weak var parent: NSWindow?

    /// Slack's gap between a control and its card's body; the pointer reaches into it.
    static let gap: CGFloat = 8
    /// The least room Slack keeps between a card and the window's edge.
    static let edgeRoom: CGFloat = 3
    /// Slack's fade in.
    static let fadeIn: TimeInterval = 0.08

    /// A card that shows nothing.
    init() {}

    /// `owner` wants `content` shown beside it as `placement` says; returns the request's number, which
    /// `showPending(_:)` takes once the delay has passed. A card already shown for `owner` changes to `content` at once
    /// (nil then). Moving between adjacent tools can also reuse the visible panel without
    /// ordering it out and restarting its fade. Other parts get a fresh delayed request.
    @discardableResult
    package func request(_ content: HoverCardContent, for owner: NSView, placement: TooltipPlacement = .above, replacing previous: NSView? = nil) -> UInt64? {
        if isShown, self.owner === owner || (previous != nil && self.owner === previous) {
            self.owner = owner
            self.content = content
            self.placement = placement
            show(fading: false)
            return nil
        }
        withdrawAll()
        self.owner = owner
        self.content = content
        self.placement = placement
        requests &+= 1
        waiting = requests
        return requests
    }

    /// `owner` no longer wants the card: it hides, and a show still waiting is dropped. A card of another part stays.
    package func withdraw(for owner: NSView) {
        guard self.owner === owner else {
            return
        }
        withdrawAll()
    }

    /// Refreshes a card already requested by this control, preserving any pending hover delay.
    func updateContent(_ content: HoverCardContent, for owner: NSView) {
        guard self.owner === owner else { return }
        self.content = content
        if isShown { show(fading: false) }
    }

    /// The delay of request `number` has passed: its card shows, unless a later request or a withdrawal came first.
    /// Nil shows whichever request waits (tests, as no test waits on a clock).
    package func showPending(_ number: UInt64? = nil) {
        guard let waiting, number == nil || number == waiting else {
            return
        }
        self.waiting = nil
        show(fading: true)
    }

    /// Hides the card and drops a waiting show, whoever it was for.
    package func withdrawAll() {
        waiting = nil
        if let panel {
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        parent = nil
        isShown = false
        owner = nil
        content = nil
    }

    /// The card's frame on screen (tests read it), while shown.
    package var frame: CGRect? {
        isShown ? panel?.frame : nil
    }

    /// The card's view (tests read and render it), while shown.
    package var view: MessageHoverCardView? {
        isShown ? panel?.card : nil
    }

    /// Shows `content` beside `owner` in the owner's window, or nothing when the owner is out of a window or hidden.
    private func show(fading: Bool) {
        // A title bar control is outside the content view the form lookup searches.
        guard let owner, let content, let window = FormKit.window(of: owner) ?? (unsafe owner.window), !owner.isHiddenOrHasHiddenAncestor else {
            withdrawAll()
            return
        }
        let panel = panel ?? HoverCardPanel()
        self.panel = panel
        panel.card.show(content)
        panel.appearance = window.effectiveAppearance
        let anchor = window.convertToScreen(owner.convert(owner.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame
        let inset = placement.edgeRoom ?? Self.edgeRoom
        let room = screen.map { $0.intersection(window.frame.insetBy(dx: inset, dy: inset)) }
        let card = panel.card
        var side = placement.side
        card.arrow = Self.arrow(for: side)
        var body = Self.body(of: card.bodySize, beside: anchor, placement: TooltipPlacement(side, distance: placement.distance), within: room)
        if let screen, side == .above || side == .aboveLeading, body.maxY > screen.maxY {
            side = .below
        } else if let screen, side == .below || side == .belowTrailing, body.minY < screen.minY {
            side = .above
        }
        if side != placement.side {
            card.arrow = Self.arrow(for: side)
            body = Self.body(of: card.bodySize, beside: anchor, placement: TooltipPlacement(side, distance: placement.distance), within: room)
        }
        card.arrowOffset = side == .after ? body.maxY - anchor.midY : anchor.midX - body.minX
        let inner = card.bodyRect
        let frame = CGRect(
            x: body.minX - inner.minX, y: body.minY - (card.frame.height - inner.maxY), width: card.frame.width, height: card.frame.height)
        panel.setFrame(frame, display: true)
        isShown = true
        // Only over the key window on screen: a window never ordered in (a test's) gets no panel on screen either.
        guard window.isVisible, window.isKeyWindow else {
            return
        }
        if parent !== window {
            parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
            parent = window
        }
        if fading {
            panel.alphaValue = 0
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeIn
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFront(nil)
        }
    }

    /// The pointer of a card on `side`.
    private static func arrow(for side: TooltipPlacement.Side) -> MessageHoverCardView.Arrow {
        switch side {
        case .above, .aboveLeading: .down
        case .below, .belowTrailing: .up
        case .after: .left
        }
    }

    /// Where the body of a card of `size` goes for a control at `anchor` (screen coordinates), as `placement` says,
    /// moved along to stay inside `room`.
    package static func body(of size: CGSize, beside anchor: CGRect, placement: TooltipPlacement, within room: CGRect?) -> CGRect {
        let gap = Self.gap + placement.distance
        var origin: CGPoint
        switch placement.side {
        case .above: origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + gap)
        case .below: origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.minY - gap - size.height)
        case .after: origin = CGPoint(x: anchor.maxX + gap, y: anchor.midY - size.height / 2)
        case .aboveLeading: origin = CGPoint(x: anchor.minX, y: anchor.maxY + gap)
        case .belowTrailing: origin = CGPoint(x: anchor.maxX - size.width, y: anchor.minY - gap - size.height)
        }
        if let room, !room.isEmpty {
            origin.x = min(max(origin.x, room.minX), room.maxX - size.width)
        }
        return CGRect(origin: origin, size: size)
    }

    /// Where a card of `size` goes centred above a part at `anchor`, or under it when `screen` has no room above.
    package static func frame(of size: CGSize, over anchor: CGRect, within screen: CGRect?) -> CGRect {
        let above = body(of: size, beside: anchor, placement: .above, within: screen)
        guard let screen, above.maxY > screen.maxY else { return above }
        return body(of: size, beside: anchor, placement: .below, within: screen)
    }
}

/// How a part's hover card reaches `HoverCard`.
@MainActor
package enum HoverCards {
    /// Asks for the card over `view` (nil withdraws it) with no delay of its own: the request waits until its handler, or
    /// a test, says the delay has passed (`HoverCard.showPending`).
    package static func immediate(_ content: HoverCardContent?, _ view: NSView) {
        if let content {
            HoverCard.shared.request(content, for: view)
        } else {
            HoverCard.shared.withdraw(for: view)
        }
    }
}

/// The panel the hover card shows in: borderless, clear outside the card, never key or main, and it lets every click
/// through to the window under it.
final class HoverCardPanel: NSPanel {
    /// The card it holds.
    let card = MessageHoverCardView(content: .tip(""), style: .init(font: { role in
        switch role {
        case .emoji: FabricFont.emoji(size: role.pointSize)
        case .emphasis: FabricFont.font(size: role.pointSize, weight: .bold, design: .standard)
        case .body, .note, .key: FabricFont.font(size: role.pointSize, weight: .regular, design: .standard)
        }
    }, colour: { role in
        switch role {
        case .fill: FabricColor.color(.hoverCardFill)
        case .edge: FabricColor.color(.hoverCardEdge)
        case .tile: FabricColor.color(.hoverCardTile)
        case .title: FabricColor.color(.hoverCardText)
        case .secondary: FabricColor.color(.hoverCardSecondaryText)
        case .subtitle: FabricColor.color(.hoverCardSubtitle)
        case .key: FabricColor.color(.hoverCardKey)
        case .presenceActive: FabricColor.color(.directoryPresence)
        case .presenceAway: FabricColor.color(.presenceAway)
        }
    }))

    /// An empty panel.
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = true
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        contentView = card
        setAccessibilityElement(false)
    }

    /// Never key: the keyboard stays where it was.
    override var canBecomeKey: Bool {
        false
    }

    /// Never main.
    override var canBecomeMain: Bool {
        false
    }
}

package import AppKit
package import FabricComponents
package import FabricPresentation
internal import FabricStrings
package import Foundation

/// The policy supplies localized copy to the shared reaction and tip card.
package typealias HoverCardContent = MessageHoverCardContent

/// The hover card of a reaction pill.
extension MessageHoverCardContent {
    /// The card of `reaction` under `gating`, its names joined as `locale` joins a list: VoiceOver's sentence
    /// (`ReactionWords`) with the reaction called by its `:name:`, as Slack's card calls it.
    package static func of(_ reaction: ReactionItem, gating: ReactionGating, locale: Locale) -> HoverCardContent {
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
        let sentence = ReactionWords.whoReacted(reaction, locale: locale, name: EmojiTable.entry(for: reaction.key)?.shortcode)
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

/// The one hover card of the app (DESIGN.md C49): a part the pointer rests on asks for it (`request`), and its timeline
/// shows it once 2.10's `tooltipDelay` has passed on its clock (`showPending`), centred above the part (under it where
/// the screen has no room above), in a borderless child panel of the part's window that never takes a click, the
/// keyboard or focus, so a hover never acts and never moves anything. It shows only over the key window and hides with
/// the app. The part withdraws it when the pointer leaves, a scroll moves the part away, a click lands on it or it leaves
/// its window. At most one card shows, for one part.
@MainActor
package final class HoverCard {
    /// The card of the app.
    package static let shared = HoverCard()

    /// The part the card is for, shown or waiting.
    package private(set) weak var owner: NSView?
    /// What it shows, or will once the delay passes.
    package private(set) var content: HoverCardContent?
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

    /// The gap between the part and the card's arrow: Slack's gap to the panel, less the arrow.
    static let gap: CGFloat = 8 - MessageHoverCardView.arrowHeight

    /// A card that shows nothing.
    init() {}

    /// `owner` wants `content` shown over it; returns the request's number, which `showPending(_:)` takes once the delay
    /// has passed. A card already shown for `owner` changes to `content` at once (nil then), and one shown for another
    /// part gives way at once.
    @discardableResult
    package func request(_ content: HoverCardContent, for owner: NSView) -> UInt64? {
        if isShown, self.owner === owner {
            self.content = content
            show()
            return nil
        }
        withdrawAll()
        self.owner = owner
        self.content = content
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

    /// The delay of request `number` has passed: its card shows, unless a later request or a withdrawal came first.
    /// Nil shows whichever request waits (tests, as no test waits on a clock).
    package func showPending(_ number: UInt64? = nil) {
        guard let waiting, number == nil || number == waiting else {
            return
        }
        self.waiting = nil
        show()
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

    /// Shows `content` over `owner` in the owner's window, or nothing when the owner is out of a window or hidden.
    private func show() {
        guard let owner, let content, let window = FormKit.window(of: owner), !owner.isHiddenOrHasHiddenAncestor else {
            withdrawAll()
            return
        }
        let panel = panel ?? HoverCardPanel()
        self.panel = panel
        panel.card.arrow = .down
        panel.card.show(content)
        panel.appearance = window.effectiveAppearance
        let anchor = window.convertToScreen(owner.convert(owner.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame
        var frame = Self.frame(of: panel.card.frame.size, over: anchor, within: screen)
        if frame.maxY <= anchor.minY {
            // Under its part, the arrow points up instead.
            panel.card.arrow = .up
            frame = Self.frame(of: panel.card.frame.size, over: anchor, within: screen)
        }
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
        panel.orderFront(nil)
    }

    /// Where a card of `size` goes for a part at `anchor` (screen coordinates): centred above it, `gap` apart, or under it
    /// when `screen` has no room above; moved along to stay inside `screen`.
    package static func frame(of size: CGSize, over anchor: CGRect, within screen: CGRect?) -> CGRect {
        var origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + gap)
        guard let screen else {
            return CGRect(origin: origin, size: size)
        }
        if origin.y + size.height > screen.maxY {
            origin.y = anchor.minY - gap - size.height
        }
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        return CGRect(origin: origin, size: size)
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
        case .body, .note: FabricFont.font(size: role.pointSize, weight: .regular, design: .standard)
        }
    }, colour: { role in
        switch role {
        case .fill: FabricColor.color(.hoverCardFill)
        case .edge: FabricColor.color(.hoverCardEdge)
        case .tile: FabricColor.color(.hoverCardTile)
        case .title: FabricColor.color(.hoverCardText)
        case .secondary: FabricColor.color(.hoverCardSecondaryText)
        }
    }))

    /// An empty panel.
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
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

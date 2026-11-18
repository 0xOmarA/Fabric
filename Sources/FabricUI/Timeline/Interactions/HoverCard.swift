package import AppKit
package import FabricPresentation
internal import FabricStrings
package import Foundation

/// What Slack's dark hover card says (DESIGN.md C49, `message-actions/062`, `066`, `010`): over a reaction pill, the
/// emoji large on a white tile and who reacted with it; over the Add Reaction pill, its tip.
package enum HoverCardContent: Sendable, Equatable {
    /// A reaction: `emoji` on the tile, then `sentence` ("Ava Chen, Ben Ortiz and 3 others reacted with Party Popper"),
    /// its leading `names` in `hoverCardText` and the rest in `hoverCardSecondaryText`, and `note` under it (how the
    /// account's own reaction is taken back, or that it cannot be here).
    case reaction(emoji: String, sentence: String, names: String?, note: String?)
    /// A control's tip, in `hoverCardText`.
    case tip(String)

    /// The card of `reaction` under `gating`, its names joined as `locale` joins a list: the sentence the pill's
    /// tooltip and VoiceOver say (`ReactionWords`), so the three never disagree.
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
        return .reaction(
            emoji: reaction.key, sentence: ReactionWords.whoReacted(reaction, locale: locale),
            names: ReactionWords.namesPart(of: reaction, locale: locale), note: note)
    }

    /// Everything the card says, in reading order, one line each: the tooltip's words.
    package var words: String {
        switch self {
        case .reaction(_, let text, _, .some(let second)): text + "\n" + second
        case .reaction(_, let text, _, .none): text
        case .tip(let text): text
        }
    }
}

/// The card's drawing: Slack's near-black rounded panel (`hoverCardFill`, 8 pt corners, a 1 pt `hoverCardEdge` in dark),
/// for a reaction a 64 pt white tile (radius 10) with the emoji at 40 pt, then the sentence centred under it, at most
/// 200 pt wide, 13 pt with the names semibold, and the note in 12 pt; for a tip its words in 13 pt semibold on one line.
package final class HoverCardView: NSView {
    /// What it shows.
    package private(set) var content: HoverCardContent

    /// The padding round a reaction card's content.
    static let padding: CGFloat = 12
    /// The emoji tile's side.
    static let tileSide: CGFloat = 64
    /// The gap between the tile and the sentence, and between the sentence and the note.
    static let gap: CGFloat = 8
    /// The widest the sentence wraps at.
    static let textWidth: CGFloat = 200
    /// A tip's padding, across and down.
    static let tipPadding = CGSize(width: 8, height: 5)
    /// The card's corners.
    static let radius: CGFloat = 8

    /// A card showing `content`, at its own size.
    package init(content: HoverCardContent) {
        self.content = content
        super.init(frame: CGRect(origin: .zero, size: Self.size(of: content)))
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override package var isFlipped: Bool {
        true
    }

    /// Shows `content`, resized to it.
    package func show(_ content: HoverCardContent) {
        self.content = content
        setFrameSize(Self.size(of: content))
        needsDisplay = true
    }

    /// The card's size for `content`.
    package static func size(of content: HoverCardContent) -> CGSize {
        switch content {
        case .reaction(_, let words, let lead, let second):
            let text = measured(sentence(words, names: lead))
            var width = max(tileSide, ceil(text.width))
            var height = padding + tileSide + gap + ceil(text.height) + padding
            if let second {
                let line = measured(note(second))
                width = max(width, ceil(line.width))
                height += gap / 2 + ceil(line.height)
            }
            return CGSize(width: width + 2 * padding, height: height)
        case .tip(let words):
            let size = tip(words).size()
            return CGSize(width: ceil(size.width) + 2 * tipPadding.width, height: ceil(size.height) + 2 * tipPadding.height)
        }
    }

    /// The size `text` takes wrapped at `textWidth`.
    static func measured(_ text: NSAttributedString) -> CGRect {
        text.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    /// The card, the tile, the emoji and the words.
    override package func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        FabricColor.color(.hoverCardFill).setFill()
        shape.fill()
        FabricColor.color(.hoverCardEdge).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        switch content {
        case .reaction(let emoji, let words, let lead, let second):
            let tile = CGRect(x: (bounds.width - Self.tileSide) / 2, y: Self.padding, width: Self.tileSide, height: Self.tileSide)
            FabricColor.color(.hoverCardTile).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 10, yRadius: 10).fill()
            let glyph = NSAttributedString(string: emoji, attributes: [.font: FabricFont.emoji(size: 40)])
            let glyphSize = glyph.size()
            glyph.draw(at: CGPoint(x: tile.midX - glyphSize.width / 2, y: tile.midY - glyphSize.height / 2))
            let text = Self.sentence(words, names: lead)
            let textTop = tile.maxY + Self.gap
            let textHeight = ceil(Self.measured(text).height)
            let textRect = CGRect(x: Self.padding, y: textTop, width: bounds.width - 2 * Self.padding, height: textHeight)
            text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            if let second {
                let noteRect = CGRect(x: Self.padding, y: textRect.maxY + Self.gap / 2, width: textRect.width, height: bounds.height - textRect.maxY)
                Self.note(second).draw(with: noteRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        case .tip(let words):
            Self.tip(words).draw(at: CGPoint(x: Self.tipPadding.width, y: Self.tipPadding.height))
        }
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The sentence, centred, its leading `names` semibold in `hoverCardText` and the rest in `hoverCardSecondaryText`.
    static func sentence(_ sentence: String, names: String?) -> NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let text = NSMutableAttributedString(
            string: sentence,
            attributes: [
                .font: FabricFont.font(size: 13, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.hoverCardSecondaryText),
                .paragraphStyle: centred,
            ])
        if let names, let range = sentence.range(of: names) {
            text.addAttributes(
                [.font: FabricFont.font(size: 13, weight: .semibold, design: .standard), .foregroundColor: FabricColor.color(.hoverCardText)],
                range: NSRange(range, in: sentence))
        }
        return text
    }

    /// The note under the sentence, centred, 12 pt.
    static func note(_ note: String) -> NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        return NSAttributedString(
            string: note,
            attributes: [
                .font: FabricFont.font(size: 12, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.hoverCardSecondaryText),
                .paragraphStyle: centred,
            ])
    }

    /// A tip's words, 13 pt semibold.
    static func tip(_ tip: String) -> NSAttributedString {
        NSAttributedString(
            string: tip, attributes: [.font: FabricFont.font(size: 13, weight: .semibold, design: .standard), .foregroundColor: FabricColor.color(.hoverCardText)])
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

    /// The gap between the part and the card.
    static let gap: CGFloat = 6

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
    package var view: HoverCardView? {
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
        panel.card.show(content)
        panel.appearance = window.effectiveAppearance
        let size = panel.card.frame.size
        let anchor = window.convertToScreen(owner.convert(owner.bounds, to: nil))
        panel.setFrame(Self.frame(of: size, over: anchor, within: (window.screen ?? NSScreen.main)?.visibleFrame), display: true)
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
    let card = HoverCardView(content: .tip(""))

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

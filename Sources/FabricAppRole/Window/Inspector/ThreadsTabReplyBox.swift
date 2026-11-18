internal import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI

/// A Threads tab card's reply box (DESIGN.md C54, Slack's Threads view, `threads/028`): the card ends in a box to reply
/// in the thread. The box is the thread's own composer, the one the thread panel holds (`AccountSession.makeThread`),
/// with the thread's one draft: what is typed survives the card's updates, its moving to the top and the panel opening
/// it. Only the card being typed in holds a live composer; every other card draws the box at rest ("Reply…"), which
/// becomes the composer on a click or a press. Nothing is sent by focus, selection or scrolling; the composer sends a
/// typing notice only once a key is typed. Return sends once through the composer's own path, and the thread is then
/// read up to the newest reply the card showed (replying is an explicit act). No "Also send to" box: Matrix has no
/// thread broadcast.
extension ThreadListViewController {
    /// The resting box's height, inside the card.
    static let replyRestHeight: CGFloat = 44
    /// The box's inset from the card's sides, and its space below.
    static let replyInset: CGFloat = 12

    /// The height of the reply row of the card of `root`: the live composer's while the card holds it, the resting box's
    /// otherwise.
    func replyHeight(of root: EventId) -> CGFloat {
        guard replyingIn == root else {
            return Self.replyRestHeight + Self.replyInset
        }
        replySurface.frame.size.width = max(table.bounds.width - 2 * Self.replyInset, 1)
        return replySurface.accessoryHeight(cardHeight: max(scrollView.contentSize.height, 1)) + Self.replyInset
    }

    /// Puts the live composer of the thread of `root` in its card's box, focused: the composer the window makes for the
    /// thread, or, when the panel shows that thread, the panel's composer takes the focus and the card keeps its box at
    /// rest (one composer per thread).
    package func reply(in root: EventId) {
        if replyingIn == root, let live = liveReply {
            FormKit.window(of: view)?.makeFirstResponder(live.composer.textView)
            return
        }
        letGoOfReply()
        guard let made = makeReplyComposer(root) else {
            return
        }
        liveReply = made
        replyingIn = root
        replySurface.bind(made.composer)
        replySurface.show(subject: ComposerSubject(name: services.title(), glyph: nil, notEncrypted: false))
        made.composer.onSent = { [weak self] in
            self?.sentReply(in: root)
        }
        replyHeightChanged(root)
        FormKit.window(of: view)?.makeFirstResponder(made.composer.textView)
    }

    /// Lets go of the live composer, its draft handed to the drafts at once, the card's box back at rest; with `root`,
    /// only when that thread's card holds it (the panel opening the thread takes the draft over).
    package func letGoOfReply(for root: EventId? = nil) {
        guard let replying = replyingIn, root == nil || root == replying else {
            return
        }
        liveReply?.composer.onSent = nil
        liveReply?.composer.keepDraftNow()
        replySurface.bind(nil)
        replySurface.removeFromSuperview()
        liveReply = nil
        replyingIn = nil
        replyHeightChanged(replying)
    }

    /// A reply went out from the card of `root`: the thread is read up to the newest reply the card showed.
    private func sentReply(in root: EventId) {
        let shown = rows.compactMap { row -> EventId? in
            guard row.id.root == root, case .item(.event(let event))? = row.item?.id else {
                return nil
            }
            return event
        }
        guard let newest = shown.last else {
            return
        }
        replied(root, newest)
    }

    /// The reply row of the card of `root` takes its new height and draws again.
    func replyHeightChanged(_ root: EventId) {
        guard let index = rows.firstIndex(where: { $0.id.root == root && $0.id.place == .reply }), let width = layoutWidth else {
            return
        }
        heights[rows[index].id] = height(of: rows[index], width: width)
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        if let view = table.rowView(atRow: index, makeIfNecessary: false) {
            configure(view, at: index)
        }
    }
}

/// A card's reply box at rest: Slack's box with its placeholder ("Reply…"), a button whose press puts the live composer
/// there. It reads as a button named Reply in Thread.
final class ThreadsTabReplyRest: NSButton {
    /// What a press does.
    var onPress: () -> Void = {}

    /// A box at rest.
    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(pressed)
        setAccessibilityLabel(L10n.actionReplyInThread())
        toolTip = L10n.actionReplyInThread()
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The box's edge and its placeholder.
    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: box, xRadius: ComposerLayout.radius, yRadius: ComposerLayout.radius)
        FabricColor.color(.composerEdge).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let words = NSAttributedString(
            string: L10n.composerPlaceholderReply(),
            attributes: [.font: FabricFont.font(size: 15, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.composerPlaceholder)])
        let size = words.size()
        words.draw(at: NSPoint(x: 12, y: (bounds.height - size.height) / 2))
    }

    /// Pressed: the live composer comes.
    @objc private func pressed() {
        onPress()
    }
}

internal import AppKit
internal import FabricComponents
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
    /// The reply field's sides in the card: the avatar column's edge, where the message box beside a conversation stands
    /// too (`ComposerLayout.sideInset`).
    static let replyFieldInset = ComposerLayout.sideInset
    /// The live message box's own space around its box: its side insets and the strip under it.
    static let replyEditorInsets = NSEdgeInsets(top: 0, left: ComposerLayout.sideInset, bottom: ComposerLayout.bottomInset, right: ComposerLayout.sideInset)

    /// The height of the reply row of the card of `root`: the field's gaps above and below (the same in both states)
    /// around the live box's height while the card holds it, the resting field's otherwise.
    func replyHeight(of root: EventId) -> CGFloat {
        let gaps = ThreadCardReplyMetrics.topGap + ThreadCardReplyMetrics.bottomGap
        guard replyingIn == root else {
            return ThreadCardReplyMetrics.height + gaps
        }
        let insets = Self.replyEditorInsets
        replySurface.frame.size.width = max(table.bounds.width - 2 * Self.replyFieldInset + insets.left + insets.right, 1)
        let box = replySurface.accessoryHeight(cardHeight: max(scrollView.contentSize.height, 1)) - insets.top - insets.bottom
        return box + gaps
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
        replySurface.show(subject: ComposerSubject(name: conversationTitle(of: root), glyph: nil, notEncrypted: false))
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
            guard row.id.root == root else {
                return nil
            }
            return row.item?.shownEvent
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
        rowMeasurements[rows[index].id] = measure(of: rows[index], width: width)
        // The card grows in the frame the box goes live in: NSTableView animates a changed height by default, which drew
        // the rows below the box at their old places for a quarter of a second.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        }
        if let view = table.rowView(atRow: index, makeIfNecessary: false) {
            configure(view, at: index)
        }
    }
}

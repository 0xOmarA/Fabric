package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings
package import FabricSync
package import FabricUI

/// A Threads tab card's reply box (DESIGN.md C54, Slack's Threads view, the reference Slack, 2026-12-05): the card ends
/// in a box to reply in the thread. The box is the thread's own composer, the one the thread panel holds
/// (`AccountSession.makeThread`), with the thread's one draft: what is typed survives the card's updates, its moving to
/// the top and the panel opening it. Only the card being typed in holds a live composer; every other card draws the
/// whole message box at rest, as Slack shows every card's message input (its formatting bar greyed, "Reply to thread…",
/// its tools and an untinted Send), and a click or a press anywhere on it makes it the live composer, focused, with no
/// change of size. Nothing is sent by focus, selection or scrolling; the composer sends a typing notice only once a key
/// is typed. Return sends once through the composer's own path, and the thread is then read up to the newest reply the
/// card showed (replying is an explicit act). No "Also send to" box: Matrix has no thread broadcast.
extension ThreadListViewController {
    /// The reply field's sides in the card: the card's content inset, where the avatars stand too, as Slack's card
    /// footer pads its message input.
    static let replyFieldInset = ActivityCardGeometry.threadContentInset
    /// The message box's own space around its box, live and at rest: its side insets and the strip under it.
    static let replyEditorInsets = NSEdgeInsets(top: 0, left: replyFieldInset, bottom: ComposerFieldMetrics.cardBottomInset, right: replyFieldInset)

    /// The height of the reply row of the card of `root`: the field's gaps above and below (the same in both states)
    /// around the live box's height while the card holds it, the box's height at rest otherwise, which an empty live
    /// box has too.
    func replyHeight(of root: EventId) -> CGFloat {
        let gaps = ThreadCardReplyMetrics.topGap + ThreadCardReplyMetrics.bottomGap
        guard replyingIn == root else {
            if panelRoot == nil, let preview = draftLayout(root) {
                let width = max(table.bounds.width - 2 * Self.replyFieldInset, 1)
                let height = max(scrollView.contentSize.height, 1)
                return preview.glassHeight(width: width, cardHeight: height, windowHeight: FormKit.window(of: view)?.contentView?.bounds.height) + gaps
            }
            return replySurface.restingGlassHeight + gaps
        }
        let insets = Self.replyEditorInsets
        replyDrop.frame.size.width = max(table.bounds.width - 2 * Self.replyFieldInset + insets.left + insets.right, 1)
        let box = replySurface.accessoryHeight(cardHeight: max(scrollView.contentSize.height, 1)) - insets.top - insets.bottom
        return box + gaps
    }

    /// Puts the live composer of the thread of `root` in its card's box, focused: the composer the window makes for the
    /// thread, or, when the panel shows that thread, the panel's composer takes the focus and the card keeps its box at
    /// rest (one composer per thread).
    package func reply(in root: EventId) {
        if replyingIn == root, let live = liveReply {
            revealReply(in: root)
            FormKit.window(of: view)?.makeFirstResponder(live.composer.textView)
            ReturningComposer.waitForDraft(in: live.composer)
            return
        }
        letGoOfReply()
        guard let made = makeReplyComposer(root, draftLayout(root)?.mentionHandles() ?? [:]) else {
            return
        }
        liveReply = made
        replyingIn = root
        requestFrame()
        made.composer.host = self
        made.composer.prompts = replyHost
        made.composer.window = FormKit.window(of: view)
        replySurface.bind(made.composer)
        replyUploads.follow(made.model)
        showReplySubject(of: root)
        made.composer.onSent = { [weak self] in
            self?.sentReply(in: root)
        }
        replyHeightChanged(root)
        revealReply(in: root)
        // History can open the reply in the same turn as reloadData, before AppKit has
        // mounted the visible row. Only an attached text view can take the keyboard.
        if FormKit.window(of: made.composer.textView) == nil {
            table.layoutSubtreeIfNeeded()
        }
        FormKit.window(of: view)?.makeFirstResponder(made.composer.textView)
        ReturningComposer.waitForDraft(in: made.composer)
    }

    /// Keep a live reply's spoken destination in step with its own card, even
    /// when another conversation is selected in the sidebar.
    func showReplySubject(of root: EventId) {
        guard let item = displayed.first(where: { $0.id == root }) else { return }
        replySurface.show(subject: ComposerSubject(name: conversationTitle(of: root), glyph: nil, notEncrypted: item.conversation.notEncrypted))
    }

    /// The reply's own emoji picker temporarily takes the keyboard for search. Keep the
    /// tools in view behind it, but let the user scroll away or focus another control.
    var visibleReplyBeingEdited: EventId? {
        guard let root = replyingIn, let live = liveReply,
            FormKit.window(of: view)?.firstResponder === live.composer.textView || live.composer.emojiPicker?.isShown == true,
            let index = rows.firstIndex(where: { $0.id.root == root && $0.id.place == .reply }),
            table.rect(ofRow: index).intersects(scrollView.contentView.bounds) else { return nil }
        return root
    }

    /// Scroll only as far as needed to see the editor and the tools below it.
    func revealReply(in root: EventId) {
        guard replyingIn == root,
            let index = rows.firstIndex(where: { $0.id.root == root && $0.id.place == .reply }),
            index < table.numberOfRows else { return }
        table.scrollRowToVisible(index)
    }

    /// An editor at the very top can keep its scroll anchor while the new reply
    /// lands entirely above it. Reveal just the sent line and keep the box in view.
    /// A reply arriving from elsewhere never moves the reader.
    func revealSentReply(in root: EventId, pending: Set<TransactionId>) {
        guard visibleReplyBeingEdited == root,
              let sent = rows.lastIndex(where: { row in
                  guard row.id.root == root, case .item(.outgoing(let transaction))? = row.item?.id else { return false }
                  return pending.contains(transaction)
              }),
              let editor = rows.firstIndex(where: { $0.id.root == root && $0.id.place == .reply }),
              editor < table.numberOfRows else { return }
        let visible = scrollView.contentView.bounds
        let top = max(table.rect(ofRow: sent).minY - 6, table.rect(ofRow: editor).maxY - visible.height, 0)
        guard top < visible.minY else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Lets go of the live composer, its draft handed to the drafts at once, the card's box back at rest; with `root`,
    /// only when that thread's card holds it (the panel opening the thread takes the draft over).
    package func letGoOfReply(for root: EventId? = nil) {
        guard let replying = replyingIn, root == nil || root == replying else {
            return
        }
        liveReply?.composer.onSent = nil
        liveReply?.composer.keepDraftNow()
        replyUploads.follow(nil)
        replySurface.bind(nil)
        replyDrop.removeFromSuperview()
        liveReply = nil
        submittedReplies.removeAll()
        replyingIn = nil
        requestFrame()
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

    /// The formatting bar was shown or hidden: every card's box takes its new height, the first row in view held at its
    /// place, so the box being typed in does not move when a card above it changes.
    func restingBoxesChanged() {
        guard let width = layoutWidth else {
            return
        }
        let replies = IndexSet(rows.indices.filter { rows[$0].id.place == .reply })
        keepingReadingPlace {
            for index in replies {
                rowMeasurements[rows[index].id] = measure(of: rows[index], width: width)
            }
            table.noteHeightOfRows(withIndexesChanged: replies)
        }
    }

    /// The reply row of the card of `root` takes its new height and draws again.
    func replyHeightChanged(_ root: EventId) {
        guard let index = rows.firstIndex(where: { $0.id.root == root && $0.id.place == .reply }), let width = layoutWidth else {
            return
        }
        let follow = visibleReplyBeingEdited == root
        rowMeasurements[rows[index].id] = measure(of: rows[index], width: width)
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        if let view = table.rowView(atRow: index, makeIfNecessary: false) {
            configure(view, at: index)
        }
        if follow { revealReply(in: root) }
    }
}

/// The reply owns focus and scrolling. The window handles file transfers and prompts using
/// the composer of this card, even on the Threads page spanning multiple rooms.
extension ThreadListViewController: ComposerHost {
    package func composerDidEditText(_ composer: ComposerController) {
        guard let root = replyingIn, composer === replyComposer,
            !replySurface.visibleRect.contains(replySurface.bounds) else { return }
        revealReply(in: root)
    }

    package func composerAttachmentsChanged(_ composer: ComposerController) {
        composerDidEditText(composer)
    }

    package func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {
        replyHost?.composer(composer, sendAttachments: attachments, placement: placement)
    }

    package func composer(_ composer: ComposerController, sendAsFile text: String) {
        replyHost?.composer(composer, sendAsFile: text)
    }

    package func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        replyHost?.composer(composer, needsFullAccountFor: action)
    }

    package func composer(_ composer: ComposerController, perform action: SlashAction) {
        replyHost?.composer(composer, perform: action)
    }

    package func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) {
        replyHost?.composer(composer, moveFocus: direction)
    }

    package func composerReturnFocus(_ composer: ComposerController) {
        FormKit.window(of: view)?.makeFirstResponder(table)
    }

    /// Up belongs to this box's thread. Its parent and the conversation behind the list are
    /// separate destinations, even when the same person wrote all three messages.
    package func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        guard let root = replyingIn, let liveReply, liveReply.composer === composer else { return .none }
        let model = liveReply.model
        return NewestOwnMessage.lookup(
            in: replies(to: root, in: model), capabilities: model.capabilities.current,
            room: .read(model.roomCapabilities.current), thread: model.key.thread)
    }

    /// Routes edits through the matching reply of the currently mounted composer.
    package func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {
        guard let root = replyingIn, let liveReply, liveReply.composer === composer,
              let event = message.event, let item = replies(to: root, in: liveReply.model).last(where: { $0.shownEvent == event }) else { return }
        performRowAction(.edit, item, root)
    }

    /// The summary is ready before the thread finishes loading, but may show only the two newest replies.
    private func replies(to root: EventId, in model: TimelineModel) -> [TimelineItem] {
        guard model.thread == .thread(root: root) else { return [] }
        let loaded = model.rows.filter { $0.shownEvent != root }
        if loaded.contains(where: { $0.shownEvent != nil }) { return loaded }
        return rows.compactMap { row in
            row.id.root == root && row.item?.shownEvent != root ? row.item : nil
        }
    }
}

/// A card's reply box at rest: the thread's message box as it rests (an unbound surface resting for a thread reply),
/// with the same entry actions as a live box. VoiceOver enters through the single reply target.
package final class ThreadsTabRestingBox: ProgrammaticView {
    /// The message box at rest.
    package let surface: ComposerSurfaceView
    /// Bind the thread's own editor before passing it the chosen tool.
    var activate: (() -> ComposerSurfaceView?)?

    /// Each of these controls both activates the card and acts on its live editor.
    private let tools: [(button: NSButton, command: ComposerControlCommand)]

    /// A box at rest following the app's formatting bar choice.
    init(formatting: ComposerFormattingPreference) {
        let surface = ComposerSurfaceView(formatting: formatting)
        self.surface = surface
        tools = [
            (surface.plusButton, .add), (surface.emojiButton, .emoji),
            (surface.mentionButton, .mention), (surface.formattingButton, .toggleFormatting),
        ]
        super.init(frame: .zero)
        surface.sideInset = ThreadListViewController.replyFieldInset
        surface.bottomInset = ComposerFieldMetrics.cardBottomInset
        surface.resting = .threadReply
        surface.resumeRestingDraft = { [weak self] in self?.activate?() }
        addSubview(surface)
        for (button, _) in tools {
            button.target = self
            button.action = #selector(openTool(_:))
        }
    }

    /// The box fills the frame the card's reply slot gives it.
    override package func layout() {
        super.layout()
        surface.frame = bounds
    }

    /// Give explicit actions their normal targets. The rest of the field
    /// (including an empty draft's arrow) just focuses this thread.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if tools.contains(where: { $0.button === hit }) ||
            (hit === surface.sendButton && surface.sendButton.isTinted) ||
            (hit === surface.draftsButton && surface.draftsButton.isEnabled) { return hit }
        if surface.chips.contains(where: { hit === $0.remove || hit.isDescendant(of: $0) }) { return hit }
        return nil
    }

    /// Activates the live reply editor when the user clicks the resting surface.
    override package func mouseDown(with event: NSEvent) {
        _ = activate?()
    }

    @objc private func openTool(_ sender: NSButton) {
        guard let tool = tools.first(where: { $0.button === sender }), let live = activate?() else { return }
        FormKit.window(of: live)?.layoutIfNeeded()
        live.layoutSubtreeIfNeeded()
        if tool.button === surface.formattingButton, live.formattingShown { return }
        live.action(for: tool.command)?()
    }

    /// The box exposes its complete controls to VoiceOver once the reply target has been pressed.
    override package func accessibilityChildren() -> [Any]? {
        []
    }
}

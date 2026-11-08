package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricSync
internal import FabricUI

/// The thread card and the rows' interactions (DESIGN.md C49 to C54): a reaction pill or emoji toggles the account's
/// reaction, Add Reaction opens the picker, the replies bar and Reply in Thread open the thread card beside the
/// conversation, and a reply's quote shows its original.
extension MainWindowController {
    /// Connects the thread card to the window: its actions fall back to the pane, its composer's host calls too, and its
    /// close button and Escape close it.
    func configureThreadCard() {
        threadCard.fallback = pane
        threadCard.composerHost = pane
        threadCard.composerPrompts = pane
        threadCard.onClose = { [weak self] in
            self?.closeThread()
        }
        threadCard.newestOwnMessage = { timeline in
            guard let model = timeline.model else {
                return .none
            }
            return NewestOwnMessage.lookup(
                in: timeline.displayed, capabilities: model.capabilities.current, room: .read(model.roomCapabilities.current), thread: model.key.thread)
        }
        threadCard.onMore = { [weak self] anchor in
            self?.showThreadRootMenu(from: anchor)
        }
    }

    /// Handles a row's interaction in `timeline`.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?) {
        guard let session, session.surface.key == timeline.account, case .item(let identity) = item.id, case .event(let event) = identity else {
            return
        }
        switch interaction {
        case .toggleReaction(let key):
            let actions = session.actions
            tasks.spawn {
                do {
                    try await actions.toggleReaction(on: event, in: timeline.room, key: key)
                } catch {
                    Log.ui.error("a reaction could not be recorded: \(String(describing: error), privacy: .public)")
                }
            }
        case .addReaction:
            react(to: event, in: timeline)
        case .openThread:
            openThread(event, in: timeline)
        case .showOriginal(let original):
            showOriginal(original, of: item, in: timeline)
        }
    }

    /// Show Original on a reply `item` of `timeline` whose original neither card shows: an original inside a thread
    /// opens the thread card at it, since the conversation hides thread replies; any other centres the conversation on
    /// it (DESIGN.md 3.9).
    private func showOriginal(_ original: EventId, of item: TimelineItem, in timeline: TimelineKey) {
        guard let session else {
            return
        }
        guard case .to(let quote) = item.content.reply, quote.event == original, let root = quote.thread else {
            session.show(timeline.room, anchor: .around(original), thread: .main)
            return
        }
        openThread(root, in: TimelineKey(account: timeline.account, room: timeline.room, thread: .main))
        threadCard.timeline.showOriginal(original)
    }

    /// Opens the thread of `root` in the thread card beside the conversation, replacing the thread shown, with focus in
    /// its composer; below 1100 pt of window width the split collapses the list pane (3.3.3).
    package func openThread(_ root: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        if case .thread(let room, let shown) = inspector.content, room == timeline.room, shown == root, split.isRightCardShown {
            threadCard.focusComposer()
            return
        }
        yieldProfilePanel()
        let thread = session.makeThread(root: root, in: timeline.room)
        let rootItem = self.timeline.displayed.first { $0.id == .item(.event(root)) }
        let replies: String =
            if let rootItem, let header = TimelineRowHeader.header(of: rootItem.content), case .root(let count, _) = header.thread {
                RowInteractionsLayout.repliesText(count)
            } else {
                ""
            }
        // The header names the thread's room only once it shows that room: while another room's header is still up
        // (the room was chosen and its facts are not read yet) its name and kind belong to the other room.
        let shown = header.content.flatMap { $0.conversation == timeline.room.rawValue ? $0 : nil }
        let roomName: String =
            if let facts = shownFacts, facts.room == timeline.room {
                conversationName(of: timeline.room, facts: facts, in: session)
            } else {
                shown?.name ?? ""
            }
        let content = ThreadCardContent(room: timeline.room, root: root, roomName: roomName, kind: Self.threadKind(shown?.kind), repliesWords: replies)
        threadCard.show(content, root: rootItem, model: thread.model, history: session.surface.pagination, composer: thread.composer)
        inspector.show(.thread(timeline.room, root: root), controller: threadCard)
        sideCard.slots.fill(.header, with: threadCard.headerSlot)
        split.showRightCard(true)
        threadCard.focusComposer()
    }

    /// The glyph the thread card's header gives a room the conversation header shows as `kind`: a number sign for a
    /// public room, the padlock otherwise and while the room's kind is not known yet.
    static func threadKind(_ kind: HeaderKind?) -> ThreadRoomKind {
        switch kind {
        case .publicRoom?: .channel
        case .privateRoom?, .person?, nil: .privateRoom
        }
    }

    /// Names the open thread's room as the conversation header now names it, when the card shows a thread of `room`:
    /// a thread opened before the room's facts were read, or a room renamed while its thread is open, takes the name
    /// and kind the header shows.
    func nameOpenThread(of room: RoomId, as header: ConversationHeaderContent) {
        guard let shown = threadCard.content, shown.room == room else {
            return
        }
        let kind = Self.threadKind(header.kind)
        if shown.roomName != header.name || shown.kind != kind {
            threadCard.rename(header.name, kind: kind)
        }
    }

    /// Closes the thread card; focus returns to the conversation's timeline.
    package func closeThread() {
        guard case .thread = inspector.content else {
            return
        }
        split.showRightCard(false)
        sideCard.slots.clear(.header)
        inspector.clear()
        threadCard.clear()
        window?.makeFirstResponder(timeline.table)
    }

    /// Lets go of the thread before the right card shows something else: its header leaves the slot and its timeline and
    /// composer their thread.
    func releaseThreadForOtherContent() {
        guard case .thread = inspector.content else {
            return
        }
        sideCard.slots.clear(.header)
        threadCard.clear()
    }

    /// Empties the right card's body. A thread shown there closes as its close button closes it: the card hides, its
    /// header leaves the slot and its timeline and composer let go of the thread, so no dead header stays over an
    /// empty body and no other account's thread stays alive.
    func clearInspector() {
        closeThread()
        inspector.clear()
    }

    /// Closes the thread card when the conversation shown is not the thread's room any more.
    func closeThreadOutsideShownRoom() {
        guard case .thread(let room, _) = inspector.content, session?.shownRoom != room else {
            return
        }
        closeThread()
    }

    /// ⋯ in the thread card's header: the root's message menu from the button.
    private func showThreadRootMenu(from anchor: NSView) {
        guard let menu = threadRootMenu() else {
            return
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
    }

    /// The message menu of the open thread's root, built from the root's item whether or not its row is scrolled into
    /// the card; nil while no thread is open.
    package func threadRootMenu() -> NSMenu? {
        guard case .thread(_, let root) = inspector.content else {
            return nil
        }
        return threadCard.timeline.messageMenu(of: .item(.event(root)))
    }
}

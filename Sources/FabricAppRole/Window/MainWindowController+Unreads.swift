internal import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI
internal import FabricWork

/// With no conversation open, the unread messages fill the reading pane.
/// Once a conversation is open the same list sits beside it.
extension MainWindowController {
    /// The Unreads list while it shows (tests read it).
    package var unreadsList: UnreadsListViewController? {
        pane.tabContent as? UnreadsListViewController ?? session?.sidebar.replacement as? UnreadsListViewController
    }

    /// A shortcut press or the roomless card reveals the list without changing the window size.
    func openAllUnreads() {
        guard let session, lockedSlots.state == .active, railPeek.target != .unreads else { return }
        closeSearch()
        if let page = pane.tabContent as? UnreadsListViewController {
            window?.makeFirstResponder(page.keyboardTarget)
            return
        }
        if browseCompactList(.unreads) { return }
        let editor = window?.firstResponder as? ComposerTextView
        // Browsing is temporary. Keep the conversation, list width and rail
        // selection together until a chosen destination needs a different tab.
        if session.listView.tab == .mentions { session.chooseView(.home, restoringConversation: false) }
        if split.listItem.isCollapsed { split.toggleListPane() }
        if !session.listView.showsUnreads || unreadsList == nil {
            session.listView.showsUnreads = true
            followListScope()
        }
        if let page = pane.tabContent as? UnreadsListViewController { window?.makeFirstResponder(page.keyboardTarget) }
        else {
            if let editor { unreadsList?.interruptedEditor = editor }
            focus.focus(.roomList)
        }
    }

    /// Typing from the list and dismissing it return to the same writer.
    /// A different conversation or a closed thread cannot take its place.
    func resumeFromUnreads(_ editor: ComposerTextView) -> Bool {
        guard let window, let content = window.contentView, editor.isDescendant(of: content),
              !editor.isHiddenOrHasHiddenAncestor,
              editor === pane.composer?.textView || editor === threadCard.composer?.textView else { return false }
        return window.makeFirstResponder(editor)
    }

    /// The menu command also takes the reader back to conversations.
    func toggleUnreadsView() {
        guard let session, lockedSlots.state == .active else { return }
        if railPeek.target == .unreads {
            railPeek.close()
        } else if session.listView.showsUnreads {
            let editor = (window?.firstResponder as? ComposerTextView) ?? unreadsList?.interruptedEditor
            session.listView.showsUnreads = false
            followListScope()
            if let editor, resumeFromUnreads(editor) { return }
            if !split.listItem.isCollapsed { focus.focus(.roomList) }
        } else {
            openAllUnreads()
        }
    }

    /// Only an explicit request for Unreads reveals message content.
    func showUnreadsList() {
        guard let session else {
            return
        }
        if let unreadsList {
            if let window, session.sidebar.replacement === unreadsList {
                focus.register(unreadsList.keyboardTarget, as: .roomList, in: window)
            }
            return
        }
        let list = makeUnreadsList(in: session) { [weak self] destination in
            self?.openUnread(destination)
        }
        list.changed = { [weak self, weak session, weak list] in
            guard let self, let session, self.session === session, let list, session.sidebar.replacement === list else { return }
            if let window { focus.register(list.keyboardTarget, as: .roomList, in: window) }
        }
        list.showRooms = { [weak self, weak list] in
            guard let self, let list, unreadsList === list else { return }
            toggleUnreadsView()
        }
        if session.shownRoom == nil, pane.tabContent == nil || UnreadsWaitingCard.isShown(in: pane) || FirstConversationCard.isShown(in: pane) {
            session.sidebar.showReplacement(nil)
            pane.showTabContent(list)
            return
        }
        if let window, let responder = window.firstResponder as? NSView, responder === session.list.table || responder.isDescendant(of: session.list.table) {
            window.makeFirstResponder(nil)
        }
        session.sidebar.showReplacement(list)
        if let window {
            focus.register(list.keyboardTarget, as: .roomList, in: window)
        }
    }

    /// Keep the current tab and conversation intact until a message is picked.
    /// A window narrowed with Unreads already showing can reuse its query and collapsed groups.
    func compactUnreadsList() -> UnreadsListViewController? {
        guard let session else { return nil }
        weak var source: UnreadsListViewController?
        let list = makeUnreadsList(in: session) { [weak self, weak session] destination in
            guard let self, let session, self.session === session, session.ui.isLive, lockedSlots.state == .active,
                let source, railPeek.popover?.content === source else { return }
            railPeek.close()
            openUnread(destination)
        }
        source = list
        if session.listView.tab == .mentions { list.backTitle = L10n.activityInboxBack() }
        list.showRooms = { [weak self, weak list] in
            guard let self, let list, railPeek.popover?.content === list else { return }
            railPeek.close()
        }
        return list
    }

    private func makeUnreadsList(in session: AccountSession, open: @escaping (Destination) -> Void) -> UnreadsListViewController {
        let account = session.surface.key
        let actions = session.actions
        let list = UnreadsListViewController(scheduler: scheduler, locale: parts.locale, open: open) { [weak self, weak session] room in
            guard let self, let session, self.session === session, session.ui.isLive, lockedSlots.state == .active else { return }
            session.ui.spawn { [weak self] ui in
                await PressRecording.record(.markRead, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                    try await actions.markRead(room)
                }
            }
        }
        list.avatars = session.avatars
        list.show(unreadsList?.model ?? UnreadGroupsModel(
            own: OwnDevice(user: session.surface.account.userId, device: session.surface.account.deviceId, account: account),
            reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler,
            formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale)))
        return list
    }

    /// Opens an unread message with the same jump flash as a search result.
    /// A thread reply opens its thread beside the conversation (`showEvent`).
    private func openUnread(_ destination: Destination) {
        guard case .event(let account, let room, let event, let thread) = destination else {
            navigate(to: destination)
            return
        }
        guard let session, session.surface.key == account, lockedSlots.state == .active else { return }
        guard case .main = thread else {
            session.revealResultOutsideDMs(room, keepingUnreads: true)
            leaveActivityForConversation(in: session)
            showEvent(event, in: room, of: account, thread: thread)
            return
        }
        openPickedRoom(room, in: session, at: event)
    }
}

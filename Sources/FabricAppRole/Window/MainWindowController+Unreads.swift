internal import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricUI
internal import FabricWork

/// The Unreads view (Slack's All unreads): View › All Unreads shows every conversation's unread messages in the Home list's
/// place and hides them again; choosing any view or space ends it. A message opens its conversation at the message, the
/// view staying; Mark as read reads its conversation as Conversation › Mark as Read does.
extension MainWindowController {
    /// The Unreads list while it shows (tests read it).
    package var unreadsList: UnreadsListViewController? {
        session?.sidebar.replacement as? UnreadsListViewController
    }

    /// A shortcut press or the roomless card reveals the list without changing the window size.
    func openAllUnreads() {
        guard let session, lockedSlots.state == .active, railPeek.target != .unreads else { return }
        closeSearch()
        if browseCompactList(.unreads) { return }
        if session.listView.tab != .home { session.chooseView(.home, restoringConversation: false) }
        if split.listItem.isCollapsed { split.toggleListPane() }
        if !session.listView.showsUnreads {
            session.listView.showsUnreads = true
            followListScope()
        }
        focus.focus(.roomList)
    }

    /// The menu command also takes the reader back to conversations.
    func toggleUnreadsView() {
        guard let session, lockedSlots.state == .active else { return }
        if railPeek.target == .unreads {
            railPeek.close()
        } else if session.listView.showsUnreads {
            session.listView.showsUnreads = false
            followListScope()
            if !split.listItem.isCollapsed { focus.focus(.roomList) }
        } else {
            openAllUnreads()
        }
    }

    /// Shows the Unreads list in the room list's place, built once while it stays the view.
    func showUnreadsList() {
        guard let session else {
            return
        }
        defer { windowHealth.refreshSidebarPalette() }
        if let unreadsList {
            if let window {
                focus.register(unreadsList.keyboardTarget, as: .roomList, in: window)
            }
            return
        }
        let list = makeUnreadsList(in: session) { [weak self] destination in
            self?.openUnread(destination)
        }
        list.changed = { [weak self, weak session, weak list] in
            guard let self, let session, let list, unreadsList === list else { return }
            session.updateFirstConversationCard()
            if let window { focus.register(list.keyboardTarget, as: .roomList, in: window) }
        }
        list.showRooms = { [weak self, weak list] in
            guard let self, let list, unreadsList === list else { return }
            toggleUnreadsView()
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
            if session.listView.tab != .home { session.chooseView(.home, restoringConversation: false) }
            openUnread(destination)
        }
        source = list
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
        guard case .main = thread else {
            showEvent(event, in: room, of: account, thread: thread)
            return
        }
        show(room, of: account, anchor: .around(event), thread: .main, record: .event(account, room, event)) { [weak self] _ in
            self?.timeline.flashSearchResult(event, marks: [])
        }
    }
}

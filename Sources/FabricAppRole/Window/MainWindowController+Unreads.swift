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

    /// View › All Unreads: shows the Unreads view in the Home list's place, or leaves it for the Home list.
    func toggleUnreadsView() {
        guard let session, lockedSlots.state == .active else {
            return
        }
        let showing = !session.listView.showsUnreads
        if showing, session.listView.tab != .home {
            session.chooseView(.home)
        }
        session.listView.showsUnreads = showing
        followListScope()
        focus.focus(.roomList)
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
        let account = session.surface.key
        let actions = session.actions
        let list = UnreadsListViewController(scheduler: scheduler, locale: parts.locale) { [weak self] destination in
            self?.openUnread(destination)
        } markRead: { [weak self, weak session] room in
            guard let session else { return }
            session.ui.spawn { ui in
                await PressRecording.record(.markRead, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                    try await actions.markRead(room)
                }
            }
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
        list.show(
            UnreadGroupsModel(
                own: OwnDevice(user: session.surface.account.userId, device: session.surface.account.deviceId, account: account),
                reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler,
                formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale)))
        if let window, let responder = window.firstResponder as? NSView, responder === session.list.table || responder.isDescendant(of: session.list.table) {
            window.makeFirstResponder(nil)
        }
        session.sidebar.showReplacement(list)
        if let window {
            focus.register(list.keyboardTarget, as: .roomList, in: window)
        }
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

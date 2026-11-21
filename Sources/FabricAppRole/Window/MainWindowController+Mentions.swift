internal import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricPresentation
internal import FabricSync
internal import FabricUI

/// The rail's Mentions view (DESIGN.md 3.5.6): View › Mentions, the rail's Mentions tab and the Dock menu's Mentions
/// choose it; the list pane shows the account's mentions in the room list's place while it is the view, and a row opens
/// its conversation at the message, which flashes, Mentions staying the view.
extension MainWindowController {
    /// The Mentions list while it shows (tests read it).
    package var mentionsList: MentionsListViewController? {
        session?.sidebar.replacement as? MentionsListViewController
    }

    /// Chooses the Mentions view.
    func showMentionsView() {
        guard let session, lockedSlots.state == .active else {
            return
        }
        session.chooseView(.mentions)
        followListScope()
    }

    /// Shows the Mentions list in the room list's place while `shown`, the room list otherwise. The list is the
    /// account's, every conversation's mentions; it is built once while it stays the view.
    func showMentionsList(_ shown: Bool) {
        guard let session else {
            return
        }
        defer { windowHealth.refreshSidebarPalette() }
        guard shown else {
            session.sidebar.showReplacement(nil)
            return
        }
        if mentionsList != nil {
            return
        }
        let account = session.surface.key
        // The account retains this list across a switch. Keep its source bound to the account whose rows it reads.
        let source = peoplePhotos.current ?? session.avatars
        let list = MentionsListViewController(
            scheduler: scheduler, locale: parts.locale, people: TimelinePeoplePhotos(source: source), keptPictures: session.keptPictures
        ) { [weak self] destination in
            self?.openMention(destination)
        }
        list.undecryptableRemedies = timeline.undecryptableRemedies
        list.show(
            MentionsListModel(
                own: OwnDevice(user: session.surface.account.userId, device: session.surface.account.deviceId, account: account), rooms: .every,
                reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler,
                formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale), older: session.surface.mentions))
        session.sidebar.showReplacement(list)
    }

    /// Opens a mention's message: a message of the main timeline shows its conversation around it with the jump flash;
    /// a thread reply opens its thread beside the conversation (`showEvent`).
    func openMention(_ destination: Destination) {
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

internal import FabricCore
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

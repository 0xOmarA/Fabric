internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricUI

/// Go to Earlier Conversation in a conversation's details (`room_upgrades.md`: a client follows `predecessor` back): the
/// conversation this one replaced, at the event its create event names, else at its tombstone, else at its end; joined
/// first only because the user asked, through the server of the create event's sender (`RoomUpgradeNavigation`). A
/// refused join is said in a message.
extension MainWindowController {
    /// Opens the conversation `room` replaced.
    func goToEarlierConversation(from room: RoomId, in session: AccountSession) {
        let upgrades = session.surface.upgrades
        let access = session.capabilities.current.tokenAccess
        let ui = session.ui
        tasks.spawn { [weak self, weak session] in
            let navigation = await upgrades.goToPredecessor(from: room, access: access)
            guard let self, let session, self.session === session else {
                return
            }
            switch navigation {
            case .open(.predecessor(let earlier, let target)), .joined(.predecessor(let earlier, let target)):
                session.show(earlier, anchor: Self.anchor(of: target), thread: .main)
            case .refused(let refusal):
                ui.inform(GuestCopy.joinRefusal(refusal), on: self.window)
            case .notRecorded:
                ui.inform(RoomAdminCopy.failure(.storage), on: self.window)
            case .open, .joined, .stoppedWaiting, .noLink:
                break
            }
        }
    }

    /// Where the earlier conversation opens for `target`.
    private static func anchor(of target: PredecessorTarget) -> TimelineAnchor {
        switch target {
        case .event(let event), .tombstone(let event): .around(event)
        case .liveEnd: .liveEnd
        }
    }
}

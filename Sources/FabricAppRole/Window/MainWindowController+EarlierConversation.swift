internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricUI

/// Go to Earlier Conversation and Join Earlier Conversation in a conversation's details (`room_upgrades.md`: a client
/// follows `predecessor` back): the conversation this one replaced, at the event its create event names, else at its
/// tombstone, else at its end. Only Join Earlier Conversation joins, through the server of the create event's sender
/// (`RoomUpgradeNavigation`), since the people there see the join; the details read first which of the two to offer
/// (`predecessorOffer`). A refused join is said in a message.
extension MainWindowController {
    /// Opens the conversation `room` replaced, joining it first only when `mayJoin` (Join Earlier Conversation). Go to
    /// Earlier Conversation on an old room the account is no longer in sends nothing, and the details read the offer
    /// again, so the row says Join where a press would join.
    func goToEarlierConversation(from room: RoomId, mayJoin: Bool, in session: AccountSession) {
        let upgrades = session.surface.upgrades
        let access = session.capabilities.current.tokenAccess
        let ui = session.ui
        let server = session.surface.account.userId.server.rawValue
        tasks.spawn { [weak self, weak session] in
            let navigation = await upgrades.goToPredecessor(from: room, access: access, mayJoin: mayJoin)
            guard let self, let session, self.session === session else {
                return
            }
            switch navigation {
            case .open(.predecessor(let earlier, let target)), .joined(.predecessor(let earlier, let target)):
                if self.details.room == room {
                    self.closeDetails()
                }
                session.show(earlier, anchor: Self.anchor(of: target), thread: .main, focusConversation: true)
            case .refused(let refusal):
                ui.inform(GuestCopy.joinRefusal(refusal, server: server), on: self.window)
            case .notRecorded:
                ui.inform(RoomAdminCopy.failure(.storage), on: self.window)
            case .wouldJoin:
                self.readEarlierOffer(of: room, in: session)
            case .open, .joined, .stoppedWaiting, .noLink:
                break
            }
        }
    }

    /// Reads what the open details of `room` offer for the conversation it replaced, and draws them again with it.
    func readEarlierOffer(of room: RoomId, in session: AccountSession) {
        let upgrades = session.surface.upgrades
        let access = session.capabilities.current.tokenAccess
        let ticket = details.ticket
        details.earlierOffer = nil
        redrawDetails(in: session)
        tasks.spawn { [weak self, weak session] in
            let offer = await upgrades.predecessorOffer(for: room, access: access)
            guard let self, let session, self.session === session, self.details.ticket == ticket, self.details.room == room else {
                return
            }
            self.details.earlierOffer = offer
            self.redrawDetails(in: session)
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

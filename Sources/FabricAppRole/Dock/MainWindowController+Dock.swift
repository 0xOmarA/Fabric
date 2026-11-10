internal import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricPresentation
internal import FabricUI

/// What the Dock menu opens in the main window (DESIGN.md 3.28.2).
extension MainWindowController {
    /// Brings the window forward, opening it if it is closed, switches it to `account` when it shows another (3.19), then
    /// chooses the rail's Mentions tab (3.5.6). The Home view's scope and filters stay as they were for the user's return
    /// to Home; an account whose store cannot be read leaves the window as it was.
    package func showMentions(of account: AccountKey) {
        bringForward()
        if let session, session.surface.key == account {
            guard isSignedIn(account) else {
                refuseSignedOut(account)
                return
            }
            chooseMentionsTab()
            return
        }
        let opener = openAccount
        tasks.spawn { [weak self] in
            let opened: AccountSession
            switch await opener(account) {
            case .opened(let session):
                opened = session
            case .notSignedIn:
                self?.refuseSignedOut(account)
                return
            case .accountsUnreadable:
                self?.refuseUnreadableAccounts()
                return
            case .unreadable:
                self?.showLastState()
                return
            }
            guard let self, self.show(session: opened) else {
                self?.refuseSignedOut(account)
                return
            }
            self.chooseMentionsTab()
        }
    }

    /// Opens `room` of `account`, switching the window's account first when it shows another (3.19), and scrolls to
    /// `message`, its oldest message still not delivered (3.28.2); at the live end when no message has a row of its own.
    package func showUndelivered(_ room: RoomId, of account: AccountKey, message: DockUndeliveredMessage?) {
        guard let message else {
            navigate(to: .room(account, .room(room), via: []))
            return
        }
        show(room, of: account, anchor: .liveEnd, thread: message.thread, record: .room(account, room)) { session in
            session.scrollTo(undelivered: message.transaction, in: room)
        }
    }

    /// Brings the window forward, opening it if it is closed, placed first on the display the run asks for
    /// (`InterfaceParts.screen`): the one show path of the main window after `present()` (the Dock and its menu,
    /// Window › Fabric, the last state, the call window's name capsule, Export Logs before its sheet begins, an
    /// activation before it navigates, `bringForward(toShow:)`).
    package func bringForward() {
        parts.presentation.orderFront(self, as: .mainWindow, screen: parts.screen)
    }

    /// Chooses the rail's Mentions tab (3.5.6): through View › Mentions' responder once one answers it (W14.4's view),
    /// and until then the session's Mentions view, which keeps the Home view's scope and filter for the return to Home.
    private func chooseMentionsTab() {
        guard let session, lockedSlots.state == .active else {
            return
        }
        if router.perform(.showMentions, sender: nil) == .noResponder {
            session.chooseView(.mentions)
        }
        followListScope()
    }
}

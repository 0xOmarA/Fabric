internal import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricPresentation
internal import FabricUI

/// What the Dock menu opens in the main window (DESIGN.md 3.28.2).
extension MainWindowController {
    /// Opens `room` of `account`, switching the window's account first when it shows another (3.19), and scrolls to
    /// `message`, its oldest message still not delivered (3.28.2); at the live end when no message has a row of its own.
    /// Nothing happens unless the press that read it, `navigation`, is still the window's newest navigation (C-223).
    package func showUndelivered(_ room: RoomId, of account: AccountKey, message: DockUndeliveredMessage?, navigation: Int) {
        guard isCurrentNavigation(navigation) else {
            return
        }
        guard let message else {
            navigate(to: .room(account, .room(room), via: []))
            return
        }
        switch message.target {
        case .item(let transaction):
            show(room, of: account, anchor: .liveEnd, thread: message.thread, record: .room(account, room)) { session in
                session.scrollTo(undelivered: transaction, in: room)
            }
        case .event(let event):
            show(room, of: account, anchor: .around(event), thread: message.thread, record: .room(account, room)) { _ in }
        }
    }

    /// Brings the window forward, opening it if it is closed, placed first on the display the run asks for
    /// (`InterfaceParts.screen`): the one show path of the main window after `present()` (the Dock and its menu,
    /// Window › Fabric, the last state, the call window's name capsule, Export Logs before its sheet begins, an
    /// activation before it navigates, `bringForward(toShow:)`).
    package func bringForward() {
        parts.presentation.orderFront(self, as: .mainWindow, screen: parts.screen)
    }
}

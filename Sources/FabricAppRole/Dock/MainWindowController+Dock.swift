internal import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricUI

/// What the Dock menu opens in the main window (DESIGN.md 3.28.2).
extension MainWindowController {
    /// Brings the window forward, opening it if it is closed, switches it to `account` when it shows another (3.19), then
    /// chooses the rail's Mentions tab (3.5.6). The Home view's scope and filters stay as they were for the user's return
    /// to Home; an account whose store cannot be read leaves the window as it was.
    package func showMentions(of account: AccountKey) {
        showWindow(nil)
        if let session, session.surface.key == account {
            chooseMentionsTab()
            return
        }
        let opener = openAccount
        tasks.spawn { [weak self] in
            guard let opened = await opener(account) else {
                self?.showLastState()
                return
            }
            self?.show(session: opened)
            self?.chooseMentionsTab()
        }
    }

    /// Chooses the rail's Mentions tab as a click on it does.
    private func chooseMentionsTab() {
        shell.rail.choose(.mentions)
        shell.rail.onTab(.mentions)
    }
}

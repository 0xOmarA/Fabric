import AppKit
import FabricComponents
import FabricUI
import Testing

/// The locked account's stand-ins (DESIGN.md 3.20.6): while locked they cover the list pane's and the conversation
/// card's bodies and hide each body whole, so what the owners show inside them meanwhile stays out of sight; when the
/// lock lifts, or the window shows an account that is not locked, the bodies come back exactly as their owners left them.
@MainActor
struct LockedAccountSlotsTests {
    /// A view the owner shows or adds while the lock holds (the conversation a relaunch restores after the lock, the
    /// transcript of a room a link opens) is hidden by its body; registering new stand-ins while locked keeps the bodies
    /// hidden; lifting the lock takes the stand-ins out and shows the bodies, inside which every view is as its owner
    /// last set it.
    @Test func lockHidesWhatTheOwnersShowWhileItHolds() {
        // Arrange
        let sidebar = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 600)), sidebarBody = NSView()
        let pane = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 600)), paneBody = NSView()
        sidebar.addSubview(sidebarBody)
        pane.addSubview(paneBody)
        let list = NSView(), status = NSTextField(labelWithString: "Loading rooms…")
        let transcript = NSView(), noRoom = NSTextField(labelWithString: "No Conversation Selected")
        transcript.isHidden = true
        [list, status].forEach(sidebarBody.addSubview)
        [transcript, noRoom].forEach(paneBody.addSubview)
        let slots = LockedAccountSlots(sidebar: LockedAccountHost(view: sidebar, body: sidebarBody), pane: LockedAccountHost(view: pane, body: paneBody))
        let first = LockedAccountViews(sidebar: NSView(), pane: NSView())
        let second = LockedAccountViews(sidebar: NSView(), pane: NSView())
        slots.register(first)

        // Act
        slots.apply(.locked)
        status.isHidden = true
        noRoom.isHidden = true
        transcript.isHidden = false
        let composer = NSView()
        paneBody.addSubview(composer)
        let whileLocked = [list, status, transcript, noRoom, composer].map(\.isHiddenOrHasHiddenAncestor)
        let standInsShown = [first.sidebar, first.pane].map(\.isHiddenOrHasHiddenAncestor)
        slots.register(second)
        let afterReregistering = [list, transcript, composer].map(\.isHiddenOrHasHiddenAncestor)
        let standIns = [sidebar.subviews.contains(second.sidebar), pane.subviews.contains(second.pane), sidebar.subviews.contains(first.sidebar)]
        slots.apply(.active)
        let unlocked = [list, status, transcript, noRoom, composer].map(\.isHiddenOrHasHiddenAncestor)

        // Assert
        #expect(whileLocked == [true, true, true, true, true])
        #expect(standInsShown == [false, false])
        #expect(afterReregistering == [true, true, true])
        #expect(standIns == [true, true, false])
        #expect(unlocked == [false, true, false, true, false])
        #expect(!sidebar.subviews.contains(second.sidebar) && !pane.subviews.contains(second.pane))
    }
}

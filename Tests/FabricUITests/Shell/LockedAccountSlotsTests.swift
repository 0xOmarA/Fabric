import AppKit
import FabricUI
import Testing

/// The locked account's stand-ins (DESIGN.md 3.20.6): while locked they cover the list pane's and the conversation
/// card's views and hide what they cover; when the lock lifts, or the window shows an account that is not locked, the
/// views come back exactly as their owners left them, so a view its owner had hidden (the list's idle status label, the
/// composer's empty notice) stays hidden.
@MainActor
struct LockedAccountSlotsTests {
    /// Lifting the lock takes the stand-ins out and shows only what they hid; registering new stand-ins while locked
    /// keeps the same views hidden and still restores only those.
    @Test func liftingTheLockShowsOnlyWhatTheLockHid() {
        // Arrange
        let sidebar = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let pane = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 600))
        let list = NSView(), status = NSTextField(labelWithString: "Loading rooms…")
        let transcript = NSView(), notice = NSTextField(labelWithString: "")
        status.isHidden = true
        notice.isHidden = true
        [list, status].forEach(sidebar.addSubview)
        [transcript, notice].forEach(pane.addSubview)
        let slots = LockedAccountSlots(sidebarHost: sidebar, paneHost: pane)
        let first = LockedAccountViews(sidebar: NSView(), pane: NSView())
        let second = LockedAccountViews(sidebar: NSView(), pane: NSView())
        slots.register(first)

        // Act
        slots.apply(.locked)
        let whileLocked = [list, status, transcript, notice].map(\.isHidden)
        slots.register(second)
        let afterReregistering = [list, status, transcript, notice].map(\.isHidden)
        let standIns = [sidebar.subviews.contains(second.sidebar), pane.subviews.contains(second.pane), sidebar.subviews.contains(first.sidebar)]
        slots.apply(.active)
        let unlocked = [list, status, transcript, notice].map(\.isHidden)

        // Assert
        #expect(whileLocked == [true, true, true, true])
        #expect(afterReregistering == [true, true, true, true])
        #expect(standIns == [true, true, false])
        #expect(unlocked == [false, true, false, true])
        #expect(!sidebar.subviews.contains(second.sidebar) && !pane.subviews.contains(second.pane))
    }
}

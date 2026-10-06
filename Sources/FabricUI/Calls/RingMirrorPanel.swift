package import AppKit
package import FabricCore

/// The in-app panel that mirrors a ringing call while the app is frontmost (ES 1.6.7).
///
/// It is a non-activating floating panel, so it never takes the keyboard from the message the user is typing,
/// and it is silent: the system ring is the only ringing sound (PN 1.9). Declining or answering from the panel
/// is the same request as from the notification's actions.
package final class RingMirrorPanel {
    /// The room that rings.
    package let room: RoomId
    /// The row inside the panel.
    package let row: RingMirrorView
    /// The panel.
    package let panel: NSPanel

    /// A panel for the ring `content` naming `name`; presses go to `onPress`.
    package init(content: RingMirrorContent, name: UserText, onPress: @escaping (CallControl) -> Void) {
        room = content.facts.room
        row = RingMirrorView(content: content, name: name, onPress: onPress)
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 64),
            styleMask: [.titled, .nonactivatingPanel, .utilityWindow, .hudWindow], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.title = CallStrings.statusIncoming
        panel.contentView = row
        panel.setContentSize(row.fittingSize)
    }

    /// Shows the panel in front; a panel that is only built (`SurfaceDisplay.held`) stays off screen.
    package func present(_ display: SurfaceDisplay) {
        switch display {
        case .onScreen: panel.orderFrontRegardless()
        case .held: return
        }
    }

    /// Closes the panel.
    package func dismiss() {
        panel.orderOut(nil)
    }
}

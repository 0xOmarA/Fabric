package import AppKit
package import FabricCore

/// The floating panel of a call (ES 1.6.7).
///
/// One controller per room shows `CallViewController` in an `NSPanel` that floats above the other windows and
/// stays when the app is not active, so a call in progress is never hidden behind the document windows. Closing
/// the panel only hides it: the session belongs to the registry, and hanging up is the hang up button's request
/// (V4). The controller reports the close to its owner, which forgets the window of an ended call.
package final class CallWindowController: NSWindowController, NSWindowDelegate {
    /// The room of the call.
    package let room: RoomId
    /// The window's content.
    package let callViewController: CallViewController
    /// Told when the user closes the panel.
    private let onClose: (RoomId) -> Void

    /// A panel for the call of `room` showing `callViewController`; `onClose` hears about the user closing it.
    package init(room: RoomId, callViewController: CallViewController, onClose: @escaping (RoomId) -> Void) {
        self.room = room
        self.callViewController = callViewController
        self.onClose = onClose
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.title = CallStrings.windowTitle
        panel.contentViewController = callViewController
        panel.setFrameAutosaveName("FabricCallWindow")
        super.init(window: panel)
        panel.delegate = self
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows the panel in front without taking the keyboard from the window the user is typing in; a panel that
    /// is only built (`SurfaceDisplay.held`) stays off screen.
    package func present(_ display: SurfaceDisplay) {
        switch display {
        case .onScreen: window?.orderFrontRegardless()
        case .held: return
        }
    }

    /// Reports the close.
    package func windowWillClose(_ notification: Notification) {
        onClose(room)
    }
}

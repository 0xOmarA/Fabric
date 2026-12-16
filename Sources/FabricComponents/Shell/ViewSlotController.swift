package import AppKit

/// The native controller for a shell slot that mounts one supplied view.
package final class ViewSlotController: ProgrammaticViewController {
    /// The view belongs to the slot for its entire lifetime.
    private let content: NSView

    /// Creates a slot for an already configured component.
    package init(content: NSView) {
        self.content = content
        super.init()
    }

    /// Mounts the existing component without adding another container or copying its state.
    override package func loadView() {
        view = content
    }
}

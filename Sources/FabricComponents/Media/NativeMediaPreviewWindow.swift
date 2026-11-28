package import AppKit

/// The native window used for Quick Look and standalone playback.
package final class NativeMediaPreviewWindow: NSWindow {
    /// The default content sizes of the two system renderers.
    nonisolated package enum Kind: Sendable {
        /// The system playback controls and player.
        case playback
        /// The system's document preview.
        case quickLook

        /// The content rectangle before the user resizes the window.
        package var frame: CGRect {
            switch self {
            case .playback: CGRect(origin: .zero, size: NativeMediaPreviewMetrics.playback)
            case .quickLook: CGRect(origin: .zero, size: NativeMediaPreviewMetrics.document)
            }
        }
    }

    /// The document series' keys, if any. Return whether the controller handled the key.
    package var onKey: (NSEvent) -> Bool = { _ in false }

    /// Installs the supplied native content without moving the window onto the screen.
    package init(_ kind: Kind, title: String, content: NSView) {
        super.init(contentRect: kind.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        self.title = title
        contentView = content
        isReleasedWhenClosed = false
    }

    /// A plain key goes to the document series first, before the view that holds the keyboard: Quick Look's own view
    /// keeps the arrow keys (it scrolls a text file), so a series that heard only the keys no view took never stepped
    /// (C-127). A key with ⌘, ⌥ or ⌃, and a key the series does not take, follow AppKit's native behaviour.
    override package func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .option, .control]), onKey(event) {
            return
        }
        super.sendEvent(event)
    }
}

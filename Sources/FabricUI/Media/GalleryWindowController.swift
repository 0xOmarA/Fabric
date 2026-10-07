package import AppKit
package import FabricCore

/// The window of a room's gallery: the gallery view in a titled, resizable window with a frame of its own per
/// room, so reopening a room's gallery puts it where the user left it.
///
/// The window closes without ending anything: the model and its tasks belong to whoever made the controller,
/// and closing only reports to `onClose` so the owner can drop both.
package final class GalleryWindowController: NSWindowController, NSWindowDelegate {
    /// The room whose files the window lists.
    package let room: RoomId
    /// The gallery view.
    package let galleryViewController: GalleryViewController
    /// Told when the user closes the window.
    private let onClose: (RoomId) -> Void

    /// A window for `room` showing `galleryViewController`; `onClose` hears about the user closing it.
    package init(room: RoomId, galleryViewController: GalleryViewController, onClose: @escaping (RoomId) -> Void) {
        self.room = room
        self.galleryViewController = galleryViewController
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true)
        window.title = MediaStrings.galleryTitle
        window.contentViewController = galleryViewController
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("FabricGallery-\(room.rawValue)")
        super.init(window: window)
        window.delegate = self
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Reports the close.
    package func windowWillClose(_ notification: Notification) {
        onClose(room)
    }
}

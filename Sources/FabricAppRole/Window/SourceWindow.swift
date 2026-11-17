package import AppKit
package import FabricCore
internal import FabricUI

/// A timeline row's View Source (ES 1.8.5): the event's JSON exactly as the store holds it, in a read-only text view of
/// its own window, so the text can be selected and copied while the room stays usable.
///
/// The text is the stored bytes, not a re-serialisation, so keys, key order and numbers are what the server sent (an
/// encrypted event shows its encrypted envelope; a redacted one its redacted form).
///
/// ```swift
/// let source = SourceWindowController(event: event, text: json)
/// source.showWindow(nil)
/// ```
package final class SourceWindowController: NSWindowController, NSWindowDelegate {
    /// Runs once when the window closes (the person closed it, or its account left), so whoever keeps the controller
    /// lets it go with the event's text.
    package var closed: @MainActor () -> Void = {}
    /// The event shown.
    package let event: String
    /// The text shown.
    package let text: String
    /// The account whose store the event is in: the window closes when that account leaves.
    package let account: AccountKey

    /// A window showing `text`, the source of `event` of `account`.
    package init(event: String, text: String, account: AccountKey) {
        self.event = event
        self.text = text
        self.account = account
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = AppCopy.sourceTitle(event)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 480))
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        let view = NSTextView(frame: scroll.bounds)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = FabricFont.font(.viewSource)
        view.autoresizingMask = [.width]
        view.string = text
        view.setAccessibilityLabel(AppCopy.sourceTitle(event))
        scroll.documentView = view
        window.contentView = scroll
        super.init(window: window)
        window.delegate = self
    }

    /// The window closes: `closed` runs once.
    package func windowWillClose(_ notification: Notification) {
        let closing = closed
        closed = {}
        closing()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

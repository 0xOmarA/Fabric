package import AppKit

/// The setup window (DESIGN 3.22.1): content the main window's default 1280 × 800 pt, where the app shows the page,
/// under a transparent title bar with the title hidden, not resizable and with its zoom button disabled, no toolbar,
/// showing one `SetupPageView`. The window's title is still
/// the page's title, for the Window menu and VoiceOver; focus moves to the new page's first empty field, or its first
/// method button.
///
/// ```swift
/// let setup = SetupWindowController(page: SetupPages.page(for: model.state, context: context), appIcon: NSApp.applicationIconImage, options: .system())
/// setup.showWindow(nil)
/// ```
package final class SetupWindowController: NSWindowController {
    /// The page view.
    package let pageView: SetupPageView

    /// A window showing `page`, with `appIcon` as step 1's header, drawn with the display settings `options`.
    package init(page: SetupPage, appIcon: NSImage?, options: DisplayOptionsSource) {
        pageView = SetupPageView(page: page, appIcon: appIcon, options: options)
        let window = SetupShortcutWindow(
            contentRect: NSRect(origin: .zero, size: SetupPageView.contentSize), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.contentView = pageView
        window.title = page.title
        super.init(window: window)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the window, focus at the page's first empty field or method button.
    override package func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        pageView.layoutSubtreeIfNeeded()
        pageView.focusIfPending()
    }

    /// Shows `page`: the title follows it, and a new page takes focus at its first empty field or method button when
    /// the page view next lays out (`SetupPageView.show(_:)`).
    package func show(_ page: SetupPage) {
        pageView.show(page)
        window?.title = page.title
    }
}


/// The separate setup window, which also answers configurable shortcuts for its current page.
private final class SetupShortcutWindow: NSWindow, ShortcutWindowDispatching {
    /// Commands supplied by the setup page.
    let shortcuts = ShortcutDispatcher()

    /// Whether an input method owns the current keys.
    var isComposing: Bool {
        (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
    }

    /// Whether a sheet has the keyboard.
    var isUnderSheet: Bool {
        attachedSheet != nil
    }

    /// Offers this window's events to the current setup controls.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isComposing {
            firstResponder?.keyDown(with: event)
            return true
        }
        return handlesShortcut(event) || super.performKeyEquivalent(with: event)
    }

    /// Also handles configured keys that AppKit sends straight to the window.
    override func sendEvent(_ event: NSEvent) {
        if !handlesShortcut(event) {
            super.sendEvent(event)
        }
    }

    /// Routes a shortcut with the actual focus and sheet state.
    private func handlesShortcut(_ event: NSEvent) -> Bool {
        shortcuts.handle(
            event, textHasFocus: firstResponder is any NSTextInputClient,
            hasMarkedText: isComposing, windowUnderSheet: isUnderSheet) == .handled
    }
}

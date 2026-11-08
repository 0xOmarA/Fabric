package import AppKit

/// The setup window (DESIGN 3.22.1): content 560 × 720 pt under a transparent title bar with the title hidden, not
/// resizable and with its zoom button disabled, no toolbar, showing one `SetupPageView`. The window's title is still
/// the page's title, for the Window menu and VoiceOver; focus moves to the new page's first empty field, or its first
/// method button.
///
/// ```swift
/// let setup = SetupWindowController(page: SetupPages.page(for: model.state, context: context), appIcon: NSApp.applicationIconImage)
/// setup.showWindow(nil)
/// ```
package final class SetupWindowController: NSWindowController {
    /// The page view.
    package let pageView: SetupPageView

    /// A window showing `page`, with `appIcon` as step 1's header.
    package init(page: SetupPage, appIcon: NSImage?) {
        pageView = SetupPageView(page: page, appIcon: appIcon)
        let window = NSWindow(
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

    /// Shows `page`: the title follows it, and a new page takes focus at its first empty field or method button.
    package func show(_ page: SetupPage) {
        let changesPage = page.title != pageView.page.title
        pageView.show(page)
        window?.title = page.title
        if changesPage {
            focusFirst()
        }
    }

    /// Moves focus to the page's first empty field, or its first method button.
    package func focusFirst() {
        guard let window, let view = pageView.initialFocus else {
            return
        }
        window.makeFirstResponder(view)
    }
}

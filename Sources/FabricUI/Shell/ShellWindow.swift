package import AppKit
internal import FabricStrings

/// The main window (DESIGN.md 3.3): full-size content under a hidden title, the unified toolbar with no separator, and the
/// two routings the shell needs.
///
/// A left mouse-down inside the title chip's drawn area goes to the chip before the usual routing (C16, P1), because
/// the chip's lower 21 pt lie below the toolbar row, where the frame view would give the click to the transcript.
/// Nothing else in the window is routed this way. Key equivalents first go to `keyEquivalents`, so a key whose item is
/// hidden still gets its answer (⌥⌘M for a guest, 3.29).
///
/// ```swift
/// let window = ShellWindow(size: NSSize(width: 1_100, height: 720))
/// window.chip = toolbar.chip
/// window.keyEquivalents = { event in controller.answerHiddenKey(event) }
/// ```
package final class ShellWindow: NSWindow {
    /// The title chip, while the toolbar shows it.
    package weak var chip: TitleChipView?
    /// Answers key equivalents before the menus do.
    package var keyEquivalents: (NSEvent) -> KeyEquivalentAnswer = { _ in .notHandled }
    /// Mouse-downs handed to the chip, for checks.
    package private(set) var chipRoutings = 0

    /// The style mask of the main window.
    package static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    /// A window of content size `size`, with 3.3's chrome.
    package init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: Self.style, backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = false
        toolbarStyle = .unified
        titlebarSeparatorStyle = .none
        title = L10n.menuFabricWindow()
    }

    /// Hands a left mouse-down inside the chip's drawn area to the chip; every other event goes the usual way.
    override package func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let chip, !chip.isHiddenOrHasHiddenAncestor,
            chip.drawnChipContains(windowPoint: event.locationInWindow)
        {
            chipRoutings += 1
            chip.mouseDown(with: event)
            return
        }
        super.sendEvent(event)
    }

    /// Gives `keyEquivalents` the first answer.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        switch keyEquivalents(event) {
        case .handled: return true
        case .notHandled: return super.performKeyEquivalent(with: event)
        }
    }
}

/// Whether the shell answered a key equivalent itself.
nonisolated package enum KeyEquivalentAnswer: Sendable, Equatable {
    /// The shell answered it (with a sheet or a beep).
    case handled
    /// The menus and the views answer it.
    case notHandled
}

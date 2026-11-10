package import AppKit
package import FabricUI

/// What the window's prompts (`SheetPrompts`) do with the window they ask on before their sheet or menu begins there.
///
/// Only while the run asks for the built-in display beside another one (`WindowScreenPlacement.target`) does anything
/// happen, and only to a window that is ordered out: closed with Close Window (Fabric keeps running) or never shown. A
/// sheet begun on such a window runs as a window of its own, which AppKit shows on the main display, so the window is
/// first placed on the built-in display and brought forward there, and the prompt then begins on it. A window in the
/// Dock (miniaturised) and the windows of a hidden app (Command-H) are left alone: a sheet begun on one waits with its
/// window and shows only when that window comes back, wherever it comes back. A prompt asked on a sheet or a child
/// window brings forward the window that sheet or child belongs to.
///
/// With no target (`FABRIC_WINDOW_SCREEN` unset, one display, no built-in display) nothing is brought forward: every
/// prompt begins on its window as it is, so a message that arrives while the window is closed, miniaturised or hidden
/// still reaches the user.
///
/// ```swift
/// let prompts = SheetPrompts(windows: .running(screen: .process))
/// ```
@MainActor
package struct PromptWindows {
    /// The run's placement: a window is brought forward only while it has a target.
    private let screen: WindowScreenPlacement
    /// Whether the app is hidden (Command-H), when its windows are ordered out until it comes back.
    private let appIsHidden: @MainActor () -> Bool

    /// Prompt windows over the placement `screen`, the app's hidden state read from `appIsHidden`.
    package init(screen: WindowScreenPlacement, appIsHidden: @escaping @MainActor () -> Bool) {
        self.screen = screen
        self.appIsHidden = appIsHidden
    }

    /// The running app's: the placement `screen`, the app hidden when `NSApplication.shared.isHidden` holds.
    package static func running(screen: WindowScreenPlacement) -> PromptWindows {
        PromptWindows(screen: screen) { NSApplication.shared.isHidden }
    }

    /// Brings forward the window a prompt on `window` belongs to (`owner(of:)`), placed on the target display first,
    /// when the run has a target and that window is ordered out: neither on screen, nor miniaturised, nor hidden with
    /// the app. A window with a controller shows through `WindowScreenPlacement.showWindow(_:)`, which places it and
    /// then calls the controller's `showWindow(_:)` (opening a closed window as every show path of it does); one
    /// without is placed, then ordered front. Nothing happens otherwise.
    package func bringForward(toAskOn window: NSWindow) {
        let owner = Self.owner(of: window)
        guard screen.target != nil, !owner.isVisible, !owner.isMiniaturized, !appIsHidden() else {
            return
        }
        if let controller = owner.windowController {
            screen.showWindow(controller)
        } else {
            screen.place(owner)
            owner.orderFront(nil)
        }
    }

    /// The top-level window `window` belongs to: `window` itself, or the window at the end of its chain of sheet and
    /// child-window parents.
    package static func owner(of window: NSWindow) -> NSWindow {
        var owner = window
        while let parent = owner.sheetParent ?? owner.parent {
            owner = parent
        }
        return owner
    }
}

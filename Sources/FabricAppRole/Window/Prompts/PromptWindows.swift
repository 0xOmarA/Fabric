internal import FabricCore
package import AppKit
package import FabricUI
internal import FabricPresentation

/// What happens to the window a sheet is about to begin on (the window's prompts, `SheetPrompts`, and the account's
/// sheets, `AccountUIScope.attach`), so AppKit never runs the sheet as a window of its own on the main display.
///
/// Only while the run asks for the built-in display beside another one (`WindowScreenPlacement.target`) does anything
/// happen, and only to a window that is ordered out: closed with Close Window (Fabric keeps running) or never shown. A
/// sheet begun on such a window runs as a window of its own, which AppKit shows unplaced, on the main display, so:
/// - while the app shows, the window is placed on the built-in display and brought forward there first;
/// - while the app is hidden (Command-H), a window that was on screen when the app hid is left alone, since it comes back
///   with the app and a sheet begun on it waits with it; a window that was closed before the hide is placed on the
///   built-in display but not ordered front (the app is hidden), so the sheet begins on a window whose frame is there;
/// - a window in the Dock (miniaturised) is left alone: a sheet begun on it waits with it and shows when it comes back.
///
/// A sheet asked on a sheet or a child window belongs to the window at the end of its chain of parents, and so does a
/// sheet still queued behind another sheet of a window, which has no parent yet: that window is the one brought forward
/// (or placed), never the sheet on its own.
///
/// With no target (`FABRIC_WINDOW_SCREEN` unset, one display, no built-in display) nothing is brought forward: every
/// sheet begins on its window as it is, as it always did. On a closed or never-shown window AppKit runs it at once as
/// a window of its own, where AppKit puts it; on a miniaturised window or a hidden app's window it waits and shows when
/// the window comes back. Either way no question is cancelled and no message is lost.
///
/// ```swift
/// let prompts = SheetPrompts(windows: .running(screen: .process))
/// ```
@MainActor
package struct PromptWindows {
    /// The run's placement: a window is brought forward only while it has a target.
    private let screen: WindowScreenPlacement
    /// The app's hidden state now: nil while it shows.
    private let hiddenApp: @MainActor () -> HiddenApp?
    /// The windows that may hold a sheet still queued behind another (the app's windows).
    private let sheetHolders: @MainActor () -> [NSWindow]

    /// Prompt windows over the placement `screen`, the app's hidden state read from `hiddenApp`, queued sheets looked
    /// for among `sheetHolders`.
    package init(
        screen: WindowScreenPlacement, hiddenApp: @escaping @MainActor () -> HiddenApp? = { nil },
        sheetHolders: @escaping @MainActor () -> [NSWindow] = { [] }
    ) {
        self.screen = screen
        self.hiddenApp = hiddenApp
        self.sheetHolders = sheetHolders
    }

    /// The running app's: the placement `screen`, the hidden state `AppHideRecord.shared` keeps, the app's windows.
    package static func running(screen: WindowScreenPlacement) -> PromptWindows {
        let record = AppHideRecord.shared
        record.start()
        return PromptWindows(screen: screen, hiddenApp: { record.hiddenApp }, sheetHolders: { NSApplication.shared.windows })
    }

    /// Brings forward the window a sheet on `window` belongs to (`owner(of:)`), placed on the target display first, when
    /// the run has a target and that window is ordered out and not miniaturised. While the app shows, a window with a
    /// controller shows through `WindowScreenPlacement.showWindow(_:)`, which places it and then calls the controller's
    /// `showWindow(_:)` (opening a closed window as every show path of it does), and one without is placed, then
    /// ordered front. While the app is hidden, a window that was closed before the hide is placed only. Nothing happens
    /// otherwise.
    package func bringForward(toAskOn window: NSWindow) {
        let owner = owner(of: window)
        guard screen.target != nil, !owner.isVisible, !owner.isMiniaturized else {
            return
        }
        if let hidden = hiddenApp() {
            if !hidden.wasOnScreen(owner) {
                screen.place(owner)
            }
            return
        }
        if let controller = owner.windowController {
            screen.showWindow(controller)
        } else {
            screen.place(owner)
            owner.orderFront(nil)
        }
    }

    /// The top-level window `window` belongs to: `window` itself, or the window at the end of its chain of sheet,
    /// child-window and queued-sheet parents (a sheet queued behind another has no sheet parent yet, so the window among
    /// the sheet holders that holds it is its parent).
    package func owner(of window: NSWindow) -> NSWindow {
        var owner = window
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(window)]
        while let parent = owner.sheetParent ?? owner.parent ?? queuedParent(of: owner), seen.insert(ObjectIdentifier(parent)).inserted {
            owner = parent
        }
        return owner
    }

    /// The window that holds `sheet` queued behind its shown sheet, nil when none does.
    private func queuedParent(of sheet: NSWindow) -> NSWindow? {
        sheetHolders().first { holder in holder !== sheet && holder.sheets.contains { $0 === sheet } }
    }
}

/// The app while it is hidden (Command-H), as `PromptWindows` reads it.
@MainActor
package struct HiddenApp {
    /// Whether a window was on screen when the app hid, so comes back with it.
    package let wasOnScreen: @MainActor (NSWindow) -> Bool

    /// The hidden app over `wasOnScreen`.
    package init(wasOnScreen: @escaping @MainActor (NSWindow) -> Bool) {
        self.wasOnScreen = wasOnScreen
    }
}

/// Which of the app's windows were on screen when it last hid: read inside the will-hide post, before AppKit orders
/// them out.
@MainActor
package final class AppHideRecord {
    /// The running app's record.
    package static let shared = AppHideRecord()
    /// The windows on screen at the last hide.
    private var onScreen = NSHashTable<NSWindow>.weakObjects()
    /// Its observation, from `start()`.
    private var observation: NotificationObservation?

    /// Observes the app's hides from now on; once.
    package func start() {
        guard observation == nil else {
            return
        }
        observation = NotificationObservation(center: .default, duringPostOf: [NSApplication.willHideNotification]) { [weak self] _ in
            self?.recordOnScreen()
        }
    }

    /// Keeps the app's windows on screen now, as the app is about to hide.
    private func recordOnScreen() {
        let windows = NSHashTable<NSWindow>.weakObjects()
        NSApplication.shared.windows.filter(\.isVisible).forEach(windows.add)
        onScreen = windows
    }

    /// The hidden app, nil while it shows.
    package var hiddenApp: HiddenApp? {
        guard NSApplication.shared.isHidden else {
            return nil
        }
        let onScreen = onScreen
        return HiddenApp { onScreen.contains($0) }
    }
}

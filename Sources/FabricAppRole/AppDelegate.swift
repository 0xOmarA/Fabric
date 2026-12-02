internal import FabricPresentation
package import AppKit
package import FabricCore
internal import FabricPlatform
package import FabricUI

/// The UI role's `NSApplicationDelegate` (ES 1.9, PN 1.8.7, 1.10.4; DESIGN.md 3.28), installed before `finishLaunching`.
///
/// It builds the window shell and installs its menu bar and the Service "Open in Fabric" (`LinkService`) in
/// `applicationWillFinishLaunching`, and hands everything that needs
/// the role's structured work to the role's one task through `AppEvents`: `x-fabric-open:` URLs (F-PN5: on cold
/// launch and while running), every activation (the activation queue reads the request rows), and termination,
/// which becomes `.terminateLater` while the runtime runs so every account yields before the process ends. Closing the
/// window never quits the app.
///
/// The menu bar's items that act on the app rather than on the main window (DESIGN.md 3.29.2: Settings…, Window ›
/// Fabric ⌘0 and Call Window, and the Help menu) keep working while another window is key and after Close Window, when
/// the main window's menu router is not in the responder chain: AppKit then reaches this delegate, the chain's last
/// object, which hands each to the main window's router. Under a sheet on the main window AppKit still reaches the
/// router as the main window's delegate, after the sheet's own responders; the router then disables every item but
/// these (`FabricMenuAction.appWide`) and the sheet's own (Hide Details under the details sheet), and this delegate is
/// not what keeps them working.
///
/// While Fabric is not the active application macOS reports no key and no main window, so AppKit's search for the
/// target of a command with none of its own (a menu item, the toolbar's and the list's buttons, which all send a
/// `FabricMenuAction`) passes no window and ends here: a press through the menu bar by Accessibility, Voice Control,
/// Switch Control or a script, or a click on a toolbar button of a window that does not take the focus first. The
/// delegate then answers every Fabric command and hands it to the target the primary window's chain holds, as AppKit
/// would have found it with the window main: the sheet up on the window first, then the window's focused responder
/// and its chain, then its delegate, the menu router. Every such control is in the main window, so the primary window
/// is the sender's window too. Validation goes the same way, so an item is enabled exactly when its command is answered.
/// While Fabric is active, and with the main window closed or in the Dock (it would not become main on activation), the
/// delegate answers none of them and nothing changes.
///
/// Every callback runs inside an `autoreleasepool` (backbone 6.4).
package final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// The composition root.
    private let composition: AppComposition
    /// Where events for the role's task go.
    private let events: AppEvents
    /// The About panel, built the first time Fabric › About Fabric is chosen and kept; a test sets a window that records
    /// how it is shown in its place, so the menu's path through the delegate is the one it checks.
    package var about: SheetWindow?
    /// Whether Fabric is the active application; a test answers it.
    package var isActive: @MainActor () -> Bool = { NSApplication.shared.isActive }
    /// The window that becomes main when Fabric is activated: the main window while it is open and not in the Dock. A
    /// test whose window never reaches the screen answers it.
    package var primaryWindow: @MainActor () -> NSWindow?
    /// The Service "Open in Fabric", which hands its text to the role's task (`AppEvent.openLink`); the application's
    /// Services provider in a bundle that declares it.
    package let linkService: LinkService

    /// A delegate of `composition`, reporting to `events`.
    package init(composition: AppComposition, events: AppEvents) {
        self.composition = composition
        self.events = events
        linkService = LinkService { [events] text in events.send(.openLink(text)) }
        primaryWindow = { [weak composition] in
            composition?.window?.window.flatMap { $0.isVisible && !$0.isMiniaturized ? $0 : nil }
        }
    }

    /// The main menu and the window shell, before the first event is handled.
    package func applicationWillFinishLaunching(_ notification: Notification) {
        autoreleasepool {
            let bar = composition.prepareWindow().menuBar
            NSApplication.shared.mainMenu = bar.menu
            NSApplication.shared.servicesMenu = bar.servicesMenu
            NSApplication.shared.windowsMenu = bar.windowsMenu
            NSApplication.shared.helpMenu = bar.helpMenu
            if LinkService.declares(in: .main) {
                NSApplication.shared.servicesProvider = linkService
            }
        }
    }

    /// AppKit has finished launching the app, its window restore and launch activation done: a suite copy's window goes on
    /// screen now (B54).
    package func applicationDidFinishLaunching(_ notification: Notification) {
        autoreleasepool {
            composition.launchEnded()
        }
    }

    /// Flushes the final normal frame even when the person quits immediately after a move or resize.
    package func applicationWillTerminate(_ notification: Notification) {
        if let window = composition.window?.window { MainWindowPlacement.save(window) }
    }

    /// URLs opened with the app: `x-fabric-open:` activations go to the activation queue.
    package func application(_ application: NSApplication, open urls: [URL]) {
        autoreleasepool {
            events.send(.open(urls.map(\.absoluteString)))
        }
    }

    /// Every activation: the queue reads the activation requests newer than its position.
    package func applicationDidBecomeActive(_ notification: Notification) {
        autoreleasepool {
            events.send(.becameActive)
        }
    }

    /// A Dock click with no visible window brings the main window back, placed first on the display the run asks for
    /// (`MainWindowController.bringForward()`).
    package func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        autoreleasepool {
            composition.window?.bringForward()
        }
        return true
    }

    /// The Dock menu (DESIGN.md 3.28.2): Not Delivered while a message is not delivered, Mentions with Show All Mentions,
    /// and New Message, built from the Dock's last read of every account's store.
    package func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        autoreleasepool {
            composition.dock?.menu()
        }
    }

    private let updateActions = ModelTasks()

    /// The actions this delegate hands to the main window's router whatever window is key (3.29.2).
    package static let appWideActions: Set<FabricMenuAction> = FabricMenuAction.appWide

    /// About Fabric when its dialog can be shown, and app-wide actions as the main window's router enables them.
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates(_:)) {
            return about?.isVisible == true || (composition.window?.canShowUtility ?? true)
        }
        if menuItem.action == #selector(showAboutFabric(_:)) {
            return composition.window?.canShowUtility ?? true
        }
        if let selector = menuItem.action, let target = inactiveTarget(for: selector) {
            return Self.enables(target, menuItem)
        }
        guard let selector = menuItem.action, let action = FabricMenuAction(selector: selector), Self.appWideActions.contains(action),
            let router = composition.window?.router
        else {
            return false
        }
        return router.validateMenuItem(menuItem)
    }

    /// Answers a Fabric command while Fabric is not active and the primary window's chain holds its target.
    nonisolated override package func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) {
            return true
        }
        guard let aSelector, Thread.isMainThread else {
            return false
        }
        return MainActor.assumeIsolated { inactiveTarget(for: aSelector) != nil }
    }

    /// Hands a Fabric command it does not implement itself to the target the primary window's chain holds.
    nonisolated override package func forwardingTarget(for aSelector: Selector!) -> Any? {
        guard let aSelector, Thread.isMainThread, let target = MainActor.assumeIsolated({ inactiveTarget(for: aSelector) }) else {
            return super.forwardingTarget(for: aSelector)
        }
        return target
    }

    /// The object that answers `selector` in the primary window's chain while Fabric is not active, as AppKit finds it
    /// with that window main: the sheet up on it and its delegate, then the window's focused responder and its chain,
    /// then the window's delegate when it is a responder (the menu router). None for a command that is not Fabric's, one
    /// this delegate implements, while Fabric is active, or with no primary window.
    package func inactiveTarget(for selector: Selector) -> NSResponder? {
        guard FabricMenuAction(selector: selector) != nil, !super.responds(to: selector), !isActive(), let window = primaryWindow() else {
            return nil
        }
        let windows = [window.attachedSheet, window].compactMap(\.self)
        for searched in windows {
            var current: NSResponder? = searched.firstResponder ?? searched
            while let responder = current {
                if responder.responds(to: selector) {
                    return responder
                }
                // Read through key-value coding, which retains it: AppKit holds the chain unretained.
                current = responder.value(forKey: "nextResponder") as? NSResponder
            }
            if let delegate = searched.delegate as? NSResponder, delegate.responds(to: selector) {
                return delegate
            }
        }
        return nil
    }

    /// Whether `target` enables `item`, as AppKit's automatic enabling asks it: its menu validation, else its interface
    /// validation, else enabled.
    private static func enables(_ target: AnyObject, _ item: NSMenuItem) -> Bool {
        if let validation = target as? any NSMenuItemValidation {
            return validation.validateMenuItem(item)
        }
        if let validation = target as? any NSUserInterfaceValidations {
            return validation.validateUserInterfaceItem(item)
        }
        return true
    }

    /// Hands `action` to the main window's router.
    private func forward(_ action: FabricMenuAction, _ sender: Any?) {
        composition.window?.router.perform(action, sender: sender)
    }

    /// Fabric › About Fabric, with Acknowledgements opening over it.
    @objc package func showAboutFabric(_ sender: Any?) {
        let main = composition.prepareWindow()
        let window = about ?? AboutPanel.window(AboutPanel.Lines(info: Bundle.main.infoDictionary ?? [:]),
                                                 icon: NSApplication.shared.applicationIconImage,
                                                 updates: { [weak self, weak main] in
            self?.about?.dismissPresented(.cancel)
            main?.openSettings(.softwareUpdates)
        }) {
            [weak main] dialog in
            main?.showUtility(dialog)
        }
        about = window
        main.showUtility(window)
    }

    /// Checks once and displays the same status as the Settings pane.
    @objc package func checkForUpdates(_ sender: Any?) {
        about?.dismissPresented(.cancel)
        let main = composition.prepareWindow()
        main.openSettings(.softwareUpdates)
        if let updates = composition.softwareUpdates { updateActions.spawn { await updates.checkNow() } }
    }

    /// Fabric › Settings….
    @objc package func openSettings(_ sender: Any?) { forward(.openSettings, sender) }
    /// Window › Fabric ⌘0: brings the main window forward, reopening it after Close Window.
    @objc package func showMainWindow(_ sender: Any?) { forward(.showMainWindow, sender) }
    /// Window › Call Window.
    @objc package func showCallWindow(_ sender: Any?) { forward(.showCallWindow, sender) }
    /// Window › Answer Call: answers the call ringing for the user, whichever window is in front.
    @objc package func answerCall(_ sender: Any?) { forward(.answerCall, sender) }
    /// Window › Decline Call: declines the call ringing for the user, whichever window is in front.
    @objc package func declineCall(_ sender: Any?) { forward(.declineCall, sender) }
    /// Help › Fabric Help.
    @objc package func showFabricHelp(_ sender: Any?) { forward(.showFabricHelp, sender) }
    /// Forwards the Help shortcut command through the normal menu route.
    @objc package func showKeyboardShortcuts(_ sender: Any?) { forward(.showKeyboardShortcuts, sender) }
    /// Help › Export Logs….
    @objc package func exportLogs(_ sender: Any?) { forward(.exportLogs, sender) }
    /// Help › Report a Problem….
    @objc package func reportProblem(_ sender: Any?) { forward(.reportProblem, sender) }
    /// Help › Contact Server Support….
    @objc package func contactServerSupport(_ sender: Any?) { forward(.contactServerSupport, sender) }

    /// Closing the last window leaves the app running (its Dock tile reopens the window).
    package func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Quitting: while the runtime runs every account yields first and the role's task replies; otherwise at once. The
    /// end of the session (log out, restart, shut down) asks nothing (`sessionEnds`); any other request may ask first.
    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        autoreleasepool {
            switch composition.phase {
            case .running, .launching, .quitting:
                switch TerminationRequest.current() {
                case .sessionEnds: events.send(.sessionEnds)
                case .quitFabric: events.send(.terminate)
                }
                return .terminateLater
            case .ended, .failed:
                return .terminateNow
            }
        }
    }
}

/// What the delegate hands to the role's task, in order.
nonisolated package enum AppEvent: Sendable, Equatable {
    /// URLs opened with the app, as text.
    case open([String])
    /// A text a person asked Fabric to open as a link: the Service "Open in Fabric", text dropped on the Dock icon.
    case openLink(String)
    /// The app became active.
    case becameActive
    /// AppKit asked to terminate; the task replies when every account yielded.
    case terminate
    case rehearsalUpdate(UUID)
    /// AppKit asked to terminate because the session ends (log out, restart, shut down): the task quits without asking,
    /// so nothing holds the session's end up, and replies when every account yielded.
    case sessionEnds
}

/// The delegate's events as a stream the role's task reads: a `TrackedStream`, so the task parked between events is a
/// tracked wait (backbone 3.7) and an event counts it busy before it is handled.
nonisolated package final class AppEvents: Sendable {
    /// The events.
    package let stream: TrackedStream<AppEvent>
    /// Their continuation.
    private let continuation: TrackedStream<AppEvent>.Continuation

    /// An empty stream.
    package init() {
        let pair = TrackedStream<AppEvent>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
    }

    /// Hands `event` to the task.
    package func send(_ event: AppEvent) {
        continuation.yield(event)
    }
}

package import AppKit
package import FabricCore
internal import FabricUI

/// The UI role's `NSApplicationDelegate` (ES 1.9, PN 1.8.7, 1.10.4), installed before `finishLaunching`.
///
/// It builds the main menu and the window shell in `applicationWillFinishLaunching`, and hands everything that needs
/// the role's structured work to the role's one task through `AppEvents`: `x-fabric-open:` URLs (F-PN5: on cold
/// launch and while running), every activation (the activation queue reads the request rows), and termination,
/// which becomes `.terminateLater` while the runtime runs so every account yields before the process ends. Closing the
/// window never quits the app.
///
/// Every callback runs inside an `autoreleasepool` (backbone 6.4).
package final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The composition root.
    private let composition: AppComposition
    /// Where events for the role's task go.
    private let events: AppEvents

    /// A delegate of `composition`, reporting to `events`.
    package init(composition: AppComposition, events: AppEvents) {
        self.composition = composition
        self.events = events
    }

    /// The main menu and the window shell, before the first event is handled.
    package func applicationWillFinishLaunching(_ notification: Notification) {
        autoreleasepool {
            let menu = MainMenuBuilder.build()
            NSApplication.shared.mainMenu = menu.menu
            NSApplication.shared.servicesMenu = menu.servicesMenu
            NSApplication.shared.windowsMenu = menu.windowsMenu
            NSApplication.shared.helpMenu = menu.helpMenu
            composition.prepareWindow()
        }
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

    /// A Dock click with no visible window brings the main window back.
    package func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        autoreleasepool {
            composition.window?.showWindow(nil)
        }
        return true
    }

    /// Closing the last window leaves the app running (its Dock tile reopens the window).
    package func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Quitting: while the runtime runs every account yields first and the role's task replies; otherwise at once.
    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        autoreleasepool {
            switch composition.phase {
            case .running, .launching, .quitting:
                events.send(.terminate)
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
    /// The app became active.
    case becameActive
    /// AppKit asked to terminate; the task replies when every account yielded.
    case terminate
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

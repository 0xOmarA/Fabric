package import AppKit
internal import FabricRuntime

/// The headless role's `NSApplicationDelegate` (PN 1.2.4, 1.8.7), installed before `finishLaunching`.
///
/// While the headless role runs alone, LaunchServices routes a Finder or Dock open of `Fabric.app` to it instead of
/// starting the UI role (F-PN23), so a reopen and a URL open go to `ActivationRelay`'s cold path, which launches a fresh
/// UI-role instance. AppKit's own termination request (logout, an Apple event) is the same stop as `SIGTERM`, with the
/// same 5-second bound (`StopBound`), and is cancelled here: the lifecycle stops the runtime and the process exits
/// itself. The notification responses reach the
/// role through the presenter's `NotificationResponseDelegate`, which hands them to the shared router.
///
/// Every callback runs inside an `autoreleasepool` (backbone 6.4).
@MainActor
package final class AgentDelegate: NSObject, NSApplicationDelegate {
    /// Where termination requests go.
    private let events: AgentEventFeed
    /// Where activations go.
    private let activations: ActivationFeed

    /// A delegate feeding `events` and `activations`.
    package init(events: AgentEventFeed, activations: ActivationFeed) {
        self.events = events
        self.activations = activations
    }

    /// A Finder or Dock open of the bundle: the UI role is launched on its last state.
    package func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        autoreleasepool {
            activations.send(.lastState)
        }
        return false
    }

    /// URLs opened with the bundle: each is relayed to a fresh UI-role instance.
    package func application(_ application: NSApplication, open urls: [URL]) {
        autoreleasepool {
            for url in urls {
                activations.send(ActivationFeed.target(of: url))
            }
        }
    }

    /// AppKit asked to quit: the lifecycle stops, and the process exits when it has.
    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        autoreleasepool {
            events.requestStop(.applicationTermination)
        }
        return .terminateCancel
    }
}

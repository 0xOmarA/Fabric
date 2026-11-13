package import AppKit
internal import FabricCore
package import FabricPlatform
internal import FabricRuntime
internal import os

/// The headless role's `NSApplicationDelegate` (PN 1.2.4, 1.8.7), installed before `finishLaunching`.
///
/// While the headless role runs alone, LaunchServices routes a Finder or Dock open of `Fabric.app` to it instead of
/// starting the UI role (F-PN23), so a reopen and a URL open go to `ActivationRelay`'s cold path, which launches a fresh
/// UI-role instance. AppKit's termination requests follow `reply(to:events:quits:)`: the end of the session stops the role
/// as `SIGTERM` does, and any other request to quit is passed on to the app. The notification responses reach the
/// role through the presenter's `NotificationResponseDelegate`, which hands them to the shared router.
///
/// Every callback runs inside an `autoreleasepool` (backbone 6.4).
@MainActor
package final class AgentDelegate: NSObject, NSApplicationDelegate {
    /// Where termination requests go.
    private let events: AgentEventFeed
    /// Where activations go.
    private let activations: ActivationFeed
    /// Where requests to quit Fabric go.
    private let quits: QuitRelayFeed

    /// A delegate feeding `events`, `activations` and `quits`.
    package init(events: AgentEventFeed, activations: ActivationFeed, quits: QuitRelayFeed) {
        self.events = events
        self.activations = activations
        self.quits = quits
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

    /// AppKit asked to quit: the reply to `TerminationRequest.current()`.
    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        autoreleasepool {
            Self.reply(to: TerminationRequest.current(), events: events, quits: quits)
        }
    }

    /// The reply to a termination `request`, with its effect on `events` and `quits`.
    ///
    /// At the end of the session (log out, restart, shut down) the role stops as `SIGTERM` makes it (launchd sends that
    /// too), within the same 5-second bound (`StopBound`), and the reply waits (`terminateLater`) while the process ends
    /// itself: a cancel would cancel the log out. Any other request is a request to quit Fabric that reached this process
    /// because both roles share the bundle identifier: the person means the app. It is passed on to the app
    /// (`quitRequested`) and cancelled here, so the agent keeps delivering; quitting it would only make launchd start it
    /// again (`KeepAlive`) with a gap in between, and background delivery is switched off in Settings, not by a quit.
    package static func reply(to request: TerminationRequest, events: AgentEventFeed, quits: QuitRelayFeed) -> NSApplication.TerminateReply {
        switch request {
        case .sessionEnds:
            Log.launch.notice("the session ends; the agent stops")
            events.requestStop(.applicationTermination)
            return .terminateLater
        case .quitFabric:
            Log.launch.notice("a request to quit Fabric reached the agent; it is passed on to the app and the agent keeps running")
            quits.send()
            return .terminateCancel
        }
    }
}

internal import AppKit
internal import UserNotifications

/// The headless role stand-in that launchd starts from the rendered plist (PN 1.2.4): `NSApplication` with
/// activation policy `.prohibited` set before the run loop starts, the notification delegate, the command
/// channel, the signal observation of its backend, an application delegate that records reopen and open requests
/// (W0-8), and nothing else.
///
/// It records its launch facts once its categories are registered, from a job of the run loop, so the record also
/// proves that the run loop serves the main actor; that is what PN-P1 (ppid 1, policy `.prohibited`, the main bundle
/// identifier, the backend) and W0-8 read, and then answers commands until it is told to quit, is unregistered or
/// receives `SIGTERM` (whose default action ends it, as launchd's `unregister()` expects).
@MainActor
struct HeadlessProbeRole {
    /// Where this role records.
    let recorder: ProbeRecorder
    /// The bundle identifier of the scratch bundle.
    let bundleIdentifier: String
    /// The backend that performs the platform calls.
    let operations: any ProbeOperations

    /// Runs the role; returns only by exiting.
    func run() async -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let responder = NotificationResponder(recorder: recorder, relay: .launchFreshInterface)
        UNUserNotificationCenter.current().delegate = responder
        let launchServices = ReopenRecorder(recorder: recorder)
        application.delegate = launchServices
        let jobs = ProbeJobs()
        let executor = CommandExecutor(
            recorder: recorder, bundleIdentifier: bundleIdentifier, operations: operations, jobs: jobs)
        let commands = DistributedListener(name: ProbeChannel.commands(of: bundleIdentifier)) { userInfo in
            executor.handle(userInfo)
        }
        let operations = self.operations
        let recorder = self.recorder
        jobs.submit {
            await operations.observeSignals(recordingWith: recorder)
        }
        jobs.submit {
            await operations.registerCategories()
            recorder.record(.launched, values: LaunchFacts.current(backend: operations.backend))
        }
        await ProbeRunLoop.run(application, performing: jobs, keepingAlive: [responder, commands, launchServices])
    }
}

/// The headless role's application delegate: records when LaunchServices hands it a reopen (a Finder or Dock
/// open of the running bundle) or an open request instead of starting a UI-role process (PN 0.3 W0-8).
@MainActor
final class ReopenRecorder: NSObject, NSApplicationDelegate {
    /// Where the requests are recorded.
    private let recorder: ProbeRecorder

    /// A delegate recording through `recorder`.
    init(recorder: ProbeRecorder) {
        self.recorder = recorder
    }

    /// Records a reopen and lets AppKit do nothing else: the headless role has no window to show.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        recorder.record(.reopened, values: ["event": "reopen"])
        return false
    }

    /// Records an open request with the number of URLs it carried.
    func application(_ application: NSApplication, open urls: [URL]) {
        recorder.record(.reopened, values: ["event": "open", "urls": String(urls.count)])
    }
}

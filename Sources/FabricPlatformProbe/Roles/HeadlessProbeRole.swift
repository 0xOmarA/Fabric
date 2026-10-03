internal import AppKit
internal import UserNotifications

/// The headless role stand-in that launchd starts from the rendered plist (PN 1.2.4): `NSApplication` with
/// activation policy `.prohibited` set before the run loop starts, the notification delegate, the command
/// channel, and nothing else.
///
/// It records its launch facts at once, which is what PN-P1 (ppid 1, policy `.prohibited`, the main bundle
/// identifier) and W0-8 read, and then answers commands until it is told to quit, is unregistered or receives
/// `SIGTERM` (whose default action ends it, as launchd's `unregister()` expects).
@MainActor
struct HeadlessProbeRole {
    /// Where this role records.
    let recorder: ProbeRecorder
    /// The bundle identifier of the scratch bundle.
    let bundleIdentifier: String

    /// Runs the role; returns only by exiting.
    func run() -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        NotificationProbe.registerCategories()
        let responder = NotificationResponder(recorder: recorder, relay: .launchFreshInterface)
        UNUserNotificationCenter.current().delegate = responder
        let executor = CommandExecutor(recorder: recorder, bundleIdentifier: bundleIdentifier)
        let commands = DistributedListener(name: ProbeChannel.commands(of: bundleIdentifier)) { userInfo in
            executor.handle(userInfo)
        }
        recorder.record(.launched, values: LaunchFacts.current())
        withExtendedLifetime(responder) {
            withExtendedLifetime(commands) {
                application.run()
            }
        }
        exit(EXIT_SUCCESS)
    }
}

internal import Foundation

/// Runs one `OneShotProbe` and exits. The record carries the parent pid, so the suite can tell a launch from the
/// shell (the test process is the parent) from one through LaunchServices (launchd is the parent, EI K13).
struct OneShotRunner {
    /// Where the outcome is recorded.
    let recorder: ProbeRecorder
    /// The bundle identifier, which names the Keychain service.
    let bundleIdentifier: String

    /// Performs `probe`, records the outcome and exits.
    func run(_ probe: OneShotProbe) -> Never {
        let context = ["probe": probe.rawValue, "ppid": String(getppid())]
        let outcome: [String: String]
        switch probe {
        case .keychainRead: outcome = KeychainProbe.perform(.read, bundleIdentifier: bundleIdentifier)
        case .keychainWrite: outcome = KeychainProbe.writeShellItem(bundleIdentifier: bundleIdentifier)
        case .keychainCleanup: outcome = KeychainProbe.perform(.delete, bundleIdentifier: bundleIdentifier)
        case .requestNotifications:
            // The owner's one-time setup: the prompt's answer arrives on the notification center's queue.
            let recorder = recorder
            NotificationProbe.requestAuthorization { decision in
                recorder.record(.oneShotResult, values: decision.merging(context) { current, _ in current })
                exit(EXIT_SUCCESS)
            }
            dispatchMain()
        }
        recorder.record(.oneShotResult, values: outcome.merging(context) { current, _ in current })
        exit(EXIT_SUCCESS)
    }
}

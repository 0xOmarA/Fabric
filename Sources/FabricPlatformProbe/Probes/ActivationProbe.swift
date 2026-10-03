internal import AppKit

/// `openFreshInstance`, the platform half of `ActivationRelay` (PN 1.8.7; PN-P3, W0-3): launch a new UI-role
/// process of this bundle with the activation argument, whether or not a UI role already runs.
@MainActor
enum ActivationProbe {
    /// The sequence a relay of a notification response passes; commands from the suite pass their own.
    static let responseSequence = 1

    /// Opens a fresh instance of the running bundle with `--activation <sequence>` and reports the launched pid
    /// or the error.
    static func openFreshInstance(sequence: Int, then report: @escaping @Sendable ([String: String]) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        configuration.arguments = [ProbeInvocation.activationOption, String(sequence)]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { application, error in
            let values: [String: String?] = [
                "sequence": String(sequence),
                "launchedPid": application.map { String($0.processIdentifier) },
                "error": error.map { String(describing: $0) },
            ]
            report(values.compactMapValues { $0 })
        }
    }
}

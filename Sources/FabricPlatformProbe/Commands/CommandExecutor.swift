internal import AppKit

/// Performs the suite's commands in a running probe role and records each outcome under the command's token.
@MainActor
struct CommandExecutor {
    /// Where outcomes are recorded; its role decides which commands this process accepts.
    let recorder: ProbeRecorder
    /// The bundle identifier, which names the agent plist and the Keychain service.
    let bundleIdentifier: String

    /// Decodes one command notification and performs it when it is addressed to this role; an undecodable one
    /// is recorded as `commandRefused` so the suite fails with the reason instead of timing out.
    func handle(_ userInfo: [String: String]) {
        do {
            let request = try ProbeRequest.decode(userInfo)
            guard request.target == recorder.role else {
                return
            }
            perform(request)
        } catch {
            let values: [String: String?] = ["reason": String(describing: error), "token": userInfo["token"]]
            recorder.record(.commandRefused, values: values.compactMapValues { $0 })
        }
    }

    /// Performs one command; asynchronous platform calls record when their completion handler runs.
    private func perform(_ request: ProbeRequest) {
        let recorder = self.recorder
        let token = request.token
        let report: @Sendable ([String: String]) -> Void = { values in
            recorder.record(.commandResult, token: token, values: values)
        }
        switch request.command {
        case .ping:
            report(LaunchFacts.current())
        case .post(let identifier):
            NotificationProbe.post(identifier: identifier, role: recorder.role, then: report)
        case .listDelivered:
            NotificationProbe.listDelivered(then: report)
        case .remove(let identifier):
            report(NotificationProbe.remove(identifier: identifier))
        case .removeAllDelivered:
            report(NotificationProbe.removeAllDelivered())
        case .authorization:
            NotificationProbe.authorization(then: report)
        case .requestAuthorization:
            NotificationProbe.requestAuthorization(then: report)
        case .keychain(let operation):
            report(KeychainProbe.perform(operation, bundleIdentifier: bundleIdentifier))
        case .register:
            report(RegistrationProbe.register(bundleIdentifier: bundleIdentifier))
        case .unregister:
            RegistrationProbe.unregister(bundleIdentifier: bundleIdentifier, then: report)
        case .registrationStatus:
            report(RegistrationProbe.status(bundleIdentifier: bundleIdentifier))
        case .resolveApplication(let pid):
            report(RunningApplicationProbe.resolve(pid: pid))
        case .openFreshInstance(let sequence):
            ActivationProbe.openFreshInstance(sequence: sequence, then: report)
        case .quit:
            report(["outcome": "quitting"])
            NSApplication.shared.terminate(nil)
        }
    }
}

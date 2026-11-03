internal import AppKit

/// Performs the suite's commands in a running probe role and records each outcome under the command's token.
@MainActor
struct CommandExecutor {
    /// Where outcomes are recorded; its role decides which commands this process accepts.
    let recorder: ProbeRecorder
    /// The bundle identifier, which names the Keychain service.
    let bundleIdentifier: String
    /// The backend that performs the platform calls.
    let operations: any ProbeOperations
    /// Where commands with asynchronous platform calls run.
    let jobs: ProbeJobs

    /// Decodes one command notification and submits it when it is addressed to this role; an undecodable one is
    /// recorded as `commandRefused` so the suite fails with the reason instead of timing out.
    func handle(_ userInfo: [String: String]) {
        do {
            let request = try ProbeRequest.decode(userInfo)
            guard request.target == recorder.role else {
                return
            }
            let executor = self
            jobs.submit {
                await executor.perform(request)
            }
        } catch {
            let values: [String: String?] = ["reason": String(describing: error), "token": userInfo["token"]]
            recorder.record(.commandRefused, values: values.compactMapValues { $0 })
        }
    }

    /// Performs one command and records its outcome under the command's token; `quit` records before it terminates
    /// the process.
    private func perform(_ request: ProbeRequest) async {
        let report = { (values: [String: String]) in
            recorder.record(.commandResult, token: request.token, values: values)
        }
        switch request.command {
        case .ping: report(LaunchFacts.current(backend: operations.backend))
        case .post(let identifier): report(await operations.post(identifier: identifier, role: recorder.role))
        case .listDelivered: report(await operations.listDelivered())
        case .remove(let identifier): report(await operations.remove(identifier: identifier))
        case .removeAllDelivered: report(await operations.removeAllDelivered())
        case .authorization: report(await operations.authorization())
        case .requestAuthorization: report(await operations.requestAuthorization())
        case .keychain(let operation): report(KeychainProbe.perform(operation, bundleIdentifier: bundleIdentifier))
        case .register: report(await operations.register())
        case .unregister: report(await operations.unregister())
        case .registrationStatus: report(await operations.registrationStatus())
        case .resolveApplication(let pid): report(await operations.resolveApplication(pid: pid))
        case .readElectronFuses(let path): report(ElectronFuseProbe.read(path: path))
        case .openFreshInstance(let sequence): report(await operations.openFreshInstance(sequence: sequence))
        case .postSignal: report(operations.postSignal())
        case .quit:
            report(["outcome": "quitting"])
            NSApplication.shared.terminate(nil)
        }
    }
}

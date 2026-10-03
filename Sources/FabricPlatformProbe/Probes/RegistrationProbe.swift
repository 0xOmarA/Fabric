internal import Foundation
internal import ServiceManagement

/// The `SMAppService` calls behind PN-P1, PN-P2 and W0-9, on the job of the bundle's rendered launch-agent plist
/// (`<bundle id>.agent.plist`, PN 1.2.1).
enum RegistrationProbe {
    /// The agent service of the running bundle.
    static func service(of bundleIdentifier: String) -> SMAppService {
        SMAppService.agent(plistName: "\(bundleIdentifier).agent.plist")
    }

    /// `register()`; reports `registered` or `failed` with the error code, and the status afterwards.
    static func register(bundleIdentifier: String) -> [String: String] {
        let agent = service(of: bundleIdentifier)
        do {
            try agent.register()
            return ["outcome": "registered", "status": statusName(agent.status)]
        } catch {
            return ["outcome": "failed", "code": String((error as NSError).code), "status": statusName(agent.status)]
        }
    }

    /// `unregister()`; reports `unregistered` or `failed` with the error code, and the status afterwards.
    static func unregister(bundleIdentifier: String, then report: @escaping @Sendable ([String: String]) -> Void) {
        let agent = service(of: bundleIdentifier)
        agent.unregister { error in
            let status = statusName(service(of: bundleIdentifier).status)
            guard let error else {
                report(["outcome": "unregistered", "status": status])
                return
            }
            report(["outcome": "failed", "code": String((error as NSError).code), "status": status])
        }
    }

    /// The current status by name.
    static func status(bundleIdentifier: String) -> [String: String] {
        ["status": statusName(service(of: bundleIdentifier).status)]
    }

    /// Stable names of `SMAppService.Status`; a case added by a later macOS is named with its raw value.
    static func statusName(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: "notRegistered"
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notFound: "notFound"
        @unknown default: "unknown(\(status.rawValue))"
        }
    }
}

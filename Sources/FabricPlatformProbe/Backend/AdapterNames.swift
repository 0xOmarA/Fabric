internal import FabricCore
internal import FabricNotify
internal import FabricPlatform
internal import FabricRuntime
internal import FabricStore
internal import Foundation

/// The record values of the adapters' answers: stable names, spelled like the direct calls' names wherever the
/// platform answer is the same (`notRegistered`, `authorized`, `granted`), so a check reads both backends alike.
enum AdapterNames {
    /// The name of a registration status; the four `SMAppService.Status` names the direct calls record.
    static func status(_ status: AgentRegistrationStatus) -> String {
        switch status {
        case .notRegistered: "notRegistered"
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notFound: "notFound"
        }
    }

    /// The values of a failed registration call: `failed` with ServiceManagement's code.
    static func failure(_ error: AgentRegistrationError) -> [String: String] {
        switch error {
        case .failed(let code): ["outcome": "failed", "code": String(code)]
        }
    }

    /// The name of the bundle's permission as the presenter reads it; `alertsOff` has no direct-call counterpart,
    /// because the direct calls name only the authorization status.
    static func authorization(_ authorization: PresenterAuthorization) -> String {
        switch authorization {
        case .authorized: "authorized"
        case .alertsOff: "alertsOff"
        case .denied: "denied"
        case .notDetermined: "notDetermined"
        }
    }

    /// The name of a permission request's answer.
    static func decision(_ outcome: AuthorizationRequestOutcome) -> String {
        switch outcome {
        case .granted: "granted"
        case .notGranted: "notGranted"
        case .failed: "failed"
        }
    }

    /// The name of a pid's classification.
    static func classification(_ process: ProbedProcess) -> String {
        switch process {
        case .headlessRole: "headlessRole"
        case .uiRole: "uiRole"
        case .unconfirmed: "unconfirmed"
        case .notRunning: "notRunning"
        }
    }

    /// The values of a cold launch: `launched`, or `failed` with the OS code.
    static func launch(_ outcome: LaunchOutcome) -> [String: String] {
        switch outcome {
        case .launched: ["outcome": "launched"]
        case .failed(let code): ["outcome": "failed", "code": String(code)]
        }
    }

    /// The values of an activator's yield: `yield` and, when a UI role runs, its pid as `target`.
    static func yield(_ outcome: ActivatorOutcome) -> [String: String] {
        switch outcome {
        case .handedOver(let pid): ["yield": "handedOver", "target": String(pid)]
        case .refused(let pid): ["yield": "refused", "target": String(pid)]
        case .noInterface: ["yield": "noInterface"]
        }
    }

    /// The name of a received process signal (the `ProcessSignal` case).
    static func signal(_ signal: ProcessSignal) -> String {
        switch signal {
        case .storeCommitted: "storeCommitted"
        case .commandsSubmitted: "commandsSubmitted"
        case .yieldRequested: "yieldRequested"
        case .ownershipReleased: "ownershipReleased"
        case .accountsChanged: ProbeSignal.name
        case .agentStatusChanged: "agentStatusChanged"
        case .activationRequested: "activationRequested"
        case .sealingAccessRequested: "sealingAccessRequested"
        case .logExportRequested: "logExportRequested"
        case .agentAccessChanged: "agentAccessChanged"
        }
    }
}

/// The notification the adapter backend posts: a `message`-category `PresenterRequest`, so it carries Fabric's Reply
/// and Mark as Read actions, with the checks' `fab1.` identifier and the same title and body as the direct calls', and no
/// sound, because a test makes none.
enum AdapterNotifications {
    /// The request for `identifier` posted by `role`; throws when the identifier is not in Fabric's format.
    static func request(identifier: String, role: ProbeRole) throws(IdentifierError) -> PresenterRequest {
        PresenterRequest(
            identifier: try NotificationIdentifier(identifier), threadIdentifier: "fab1.probe", category: .message,
            content: RenderedNotificationText(
                title: "Fabric platform probe", subtitle: nil,
                body: "Posted by the \(role.rawValue) role (pid \(ProcessInfo.processInfo.processIdentifier)) as \(identifier)."),
            sound: .none, interruption: .active, activation: ActivationURL(.healthFix(.agent)), relevance: .other,
            marker: .plain)
    }
}

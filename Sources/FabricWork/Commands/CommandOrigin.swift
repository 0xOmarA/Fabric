package import FabricCore
package import FabricJSON

/// Where a command came from (backbone 4.3). Part of every command's sealed envelope, frozen with FabricWork
/// in PLAN W0.4 so the agent role's `CommandSubmitter` carries it from wave 0; the importer keeps it on the
/// intent payload envelope (`IntentSource.command`), and DC and PN read it from the intent (a parked or failed
/// intent with `.notificationResponse` raises PN's `responseNotSent` alert, PN 1.7.3, 1.8.7).
///
/// JSON form: `{"type":"ui"}`, `{"type":"notificationResponse","identifier":"fab1...."}`, `{"type":"agent"}`.
package enum CommandOrigin: Sendable, Hashable, JSONCodable {
    /// A user action in the app's UI.
    case ui
    /// A notification action (reply, Mark as Read, invite answer, call decline), with the notification's
    /// identifier (a FabricCore value; PN 1.7.10 defines its encoding).
    case notificationResponse(NotificationIdentifier)
    /// Work the agent role submits on its own behalf.
    case agent

    /// The JSON object form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .ui: ["type": "ui"]
        case .notificationResponse(let identifier):
            ["type": "notificationResponse", "identifier": identifier.jsonValue()]
        case .agent: ["type": "agent"]
        }
    }

    /// Decodes the JSON object form; an unknown `type` is refused, never read as a default.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "type") {
        case "ui": self = .ui
        case "notificationResponse":
            self = .notificationResponse(try json.decode(NotificationIdentifier.self, at: "identifier"))
        case "agent": self = .agent
        default:
            throw JSONDecodingError(
                path: [.key("type")], failure: .constraint(JSONConstraintViolation(rule: "work.commandOrigin.type")))
        }
    }
}

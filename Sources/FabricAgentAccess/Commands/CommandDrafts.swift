internal import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// A command a body prepared and the framework has not yet checked or submitted (agent access 5.4, 6.0): the
/// engine's own payload with its kind, version, lane, class and submission rule, all taken from the kind's
/// registration. It carries no identity and no origin: the gateway gives it both, after its checks.
package struct PreparedCommand: Sendable, Equatable {
    /// The kind.
    package let kind: CommandKindID
    /// The payload's current version.
    package let payloadVersion: PayloadVersion
    /// The import lane: the room's for a room effect, so an agent's send never reorders the user's.
    package let lane: Lane
    /// The payload as JSON.
    package let payload: JSONValue
    /// The class the payload value declares (4.2 rule 1).
    package let actionClass: PayloadActionClass
    /// Which submission contexts may submit the kind.
    package let submission: SubmissionRule
    /// Who submits an allowed step of the kind: the agent, or the app's step-consent submitter (4.7).
    package let consent: ConsentRule
    /// What other people would see of it (`OthersSee.effects(of:)`); `nil` for a kind that table does not list.
    package let othersSee: Set<VisibleEffect>?

    /// A prepared command from its parts; only `CommandDrafts` and the gateway's cancel route build one.
    init(
        kind: CommandKindID, payloadVersion: PayloadVersion, lane: Lane, payload: JSONValue, actionClass: PayloadActionClass,
        submission: SubmissionRule, consent: ConsentRule, othersSee: Set<VisibleEffect>? = nil
    ) {
        self.kind = kind
        self.payloadVersion = payloadVersion
        self.lane = lane
        self.payload = payload
        self.actionClass = actionClass
        self.submission = submission
        self.consent = consent
        self.othersSee = othersSee
    }

    /// The conversation the command acts in: its room lane's room.
    var room: RoomId? {
        guard case .serial(.room(let room)) = lane else {
            return nil
        }
        return room
    }
}

/// Builds `PreparedCommand` values from any registered engine command payload (agent access 6.0). `prepare` takes only
/// a `RegisteredCommandPayload`, so a tool over an unregistered kind does not compile; a kind's convenience a tool wants
/// is the engine's own or an extension in the tool's file, never a member here.
package struct CommandDrafts: Sendable {
    /// The drafts of a body; only the framework builds them.
    init() {}

    /// The command for `payload`, on `room`'s lane when it acts in a room the grant's resolver returned, else on the
    /// independent lane.
    package func prepare<Payload: RegisteredCommandPayload>(_ payload: Payload, in room: VisibleRoom?) throws(ToolError) -> PreparedCommand {
        let version: PayloadVersion
        do {
            version = try PayloadVersionRange(Payload.payloadVersions).current
        } catch {
            throw .internalFault(FaultReference.logged("a registered kind declares no usable payload version"))
        }
        return PreparedCommand(
            kind: Payload.kind, payloadVersion: version, lane: room.map { .serial(.room($0.id)) } ?? .independent, payload: payload.jsonValue(),
            actionClass: payload.actionClass, submission: Payload.submission, consent: Payload.consent, othersSee: OthersSee.effects(of: payload))
    }
}

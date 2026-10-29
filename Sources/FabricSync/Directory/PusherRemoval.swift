package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork

/// Settings › Notifications' removal of a pusher another client registered (`pusher.yaml` `postPusher` with
/// `"kind": null`; PN 1.x "Settings lists the account's pushers and can delete one"; DC 12.1): imported as one durable
/// `sync.removePusher` intent, so a removal made offline or lost in a kill is sent once the account is online again.
///
/// ```swift
/// _ = try await submitter.submit(try Command(RemovePusherCommand(pusher.identity), lane: .independent, origin: .ui))
/// ```
package struct RemovePusherCommand: CommandPayload {
    /// `sync.removePusher`.
    package static let kind = CommandKindID("sync.removePusher")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The pusher to remove.
    package let pusher: PusherIdentity

    /// The removal of `pusher`.
    package init(_ pusher: PusherIdentity) {
        self.pusher = pusher
    }

    /// Decodes `{"pusher"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        pusher = try json.decode(PusherIdentity.self, at: "pusher")
    }

    /// Encodes `{"pusher"}`.
    package func jsonValue() -> JSONValue {
        ["pusher": pusher.jsonValue()]
    }
}

/// `sync.removePusher`: one `POST /pushers/set` with `"kind": null` (`RemovePusher`), the app ID and push key the
/// server listed. Deleting a pusher is idempotent: a repeat after a lost response deletes nothing more, and a pusher
/// already gone (`M_NOT_FOUND` from a server that says so) is done. Independent of every lane.
///
/// ```swift
/// try PusherRemoval(device: own, sender: coordinator).register(into: &kinds)
/// ```
package struct RemovePusherKind: IntentKind {
    /// `sync.removePusher`.
    package static let id = IntentKindID("sync.removePusher")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The only step.
    package static let initialStep = RemovePusherStep.remove
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// Kept so Settings can follow the removal to its end (`IntentFollower`): a deletion leaves no other trace in the
    /// store.
    package static let succeededRetention = SucceededRetention.keepForDisplay

    /// The device the request is sent for.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender

    /// A kind sending for `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.device = device
        self.sender = sender
    }

    /// One idempotent request, confirmed by its response.
    package func placement(of step: RemovePusherStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent.
    package func lane(for payload: RemovePusherPayload) -> Lane {
        .independent
    }

    /// No local step.
    package func runLocal(_ step: RemovePusherStep, _ payload: RemovePusherPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RemovePusherStep, RemovePusherPayload>
    {
        .failed(.localFault)
    }

    /// `POST /pushers/set` with `"kind": null`.
    package func runRemote(_ step: RemovePusherStep, _ payload: RemovePusherPayload, trace: TraceID) async throws(RemoteFailure) -> PusherRemoved {
        let pusher = payload.command.pusher
        do {
            _ = try await sender.send(
                RemovePusher(appId: pusher.appId, pushkey: pusher.pushkey.revealForRequest()), scope: device.scope, options: SendOptions(trace: trace))
        } catch {
            throw RemoteFailure(error)
        }
        return PusherRemoved()
    }

    /// Done once the server answered.
    package func record(_ step: RemovePusherStep, _ response: PusherRemoved, _ payload: RemovePusherPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RemovePusherStep, RemovePusherPayload>
    {
        .succeeded
    }

    /// A pusher the server says is not there is already removed; every other rejection is a failure the user sees.
    package func interpret(_ rejection: ErrorCode, at step: RemovePusherStep) -> RejectionMeaning {
        rejection.rawValue == "M_NOT_FOUND" ? .alreadyDone : .failure
    }

    /// Never asked: the request is idempotent and confirmed by its response.
    package func verify(_ step: RemovePusherStep, _ payload: RemovePusherPayload, trace: TraceID) async -> VerificationOutcome<PusherRemoved> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: RemovePusherStep, _ payload: RemovePusherPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The same deletion again.
    package func resumption(of step: RemovePusherStep) -> Resumption<RemovePusherStep> {
        .resendCommittedBytes
    }
}

/// The steps of `sync.removePusher`.
package enum RemovePusherStep: String, IntentStep {
    /// The request.
    case remove
}

/// The server's empty answer to a removal.
package struct PusherRemoved: Sendable, Hashable, JSONCodable {
    /// The answer.
    package init() {}

    /// Decodes `{}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        _ = try json.members()
    }

    /// Encodes `{}`.
    package func jsonValue() -> JSONValue {
        .object(JSONObject())
    }
}

/// The persisted state of one `sync.removePusher`: the command.
///
/// JSON form `{"command"}`.
package struct RemovePusherPayload: IntentPayload {
    /// What to remove.
    package let command: RemovePusherCommand

    /// A payload of `command`.
    package init(command: RemovePusherCommand) {
        self.command = command
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        command = try json.decode(RemovePusherCommand.self, at: "command")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["command": command.jsonValue()]
    }
}

/// Imports `RemovePusherCommand`: one independent intent.
struct RemovePusherHandler: CommandHandler {
    /// The payload.
    typealias Payload = RemovePusherCommand
    /// Creates the intent; its registry holds `RemovePusherKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<RemovePusherCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<RemovePusherKind>(command: command.context, payload: RemovePusherPayload(command: command.payload)), in: &txn)
    }
}

/// The owner's registration of pusher removal: the kind and its command's import.
package struct PusherRemoval: Sendable {
    /// The device the requests are sent for.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender

    /// Removal for `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.device = device
        self.sender = sender
    }

    /// Registers `RemovePusherKind`.
    package func register(into kinds: inout IntentKindRegistry) throws(IntentRegistrationError) {
        try kinds.register(RemovePusherKind(device: device, sender: sender))
    }

    /// Registers the import of `RemovePusherCommand` over `kinds`, which must hold `RemovePusherKind`.
    package func register(into handlers: inout CommandHandlerRegistry, kinds: IntentKindRegistry) throws(CommandRegistrationError) {
        try handlers.register(RemovePusherHandler(creator: IntentCreator(kinds: kinds)))
    }
}

/// Settings › Notifications' pushers (DESIGN 3.24.5; PN pusher removal; DC 12.1): the list other clients registered,
/// read from the server each time the pane asks, and the removal of one, recorded as a durable `sync.removePusher`
/// command so it is sent once the account is online.
///
/// ```swift
/// let pushers = try await surface.pushers.list(trace: .random())
/// _ = try await surface.pushers.remove(pushers[0])
/// ```
package struct PusherSettings: Sendable {
    /// The account's reads.
    private let directory: DirectoryReader
    /// Where removals are recorded.
    private let commands: any CommandSubmitter

    /// The pushers `directory` lists, removed through `commands`.
    package init(directory: DirectoryReader, commands: any CommandSubmitter) {
        self.directory = directory
        self.commands = commands
    }

    /// The pushers registered on the account, by any client.
    package func list(trace: TraceID) async throws(NetworkFailure) -> [PusherSummary] {
        try await directory.pushers(trace: trace)
    }

    /// Records the removal of `pusher`, by the app ID and push key the list gave.
    package func remove(_ pusher: PusherSummary) async throws(CommandSubmitFailure) -> CommandReceipt {
        let command: Command
        do {
            command = try Command(RemovePusherCommand(pusher.identity), lane: .independent, origin: .ui)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "sync.removePusher declares invalid payload versions")))
        }
        return try await commands.submit(command)
    }
}

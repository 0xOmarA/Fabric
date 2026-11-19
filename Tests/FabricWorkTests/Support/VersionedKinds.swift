import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// A kind that has released two payload versions (attack R3-INTEGRITY-10): version 1 is `{room, text}`,
/// version 2 adds `priority`. This build reads both and writes version 2.
struct VersionedKind: IntentKind {
    /// `test.versioned`.
    static let id = IntentKindID("test.versioned")
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = VersionedStep.deliver
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// Versions 1 and 2.
    static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)

    /// The server.
    let server: FakeServer

    /// Version 1 has no priority (read as 0); version 2 has one.
    static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> VersionedPayload {
        switch version.value {
        case 1:
            return VersionedPayload(
                room: try json.decode(RoomId.self, at: "room"), text: try json.decode(String.self, at: "text"),
                priority: 0)
        case 2:
            return try VersionedPayload(json: json)
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "test.versioned.version")))
        }
    }

    /// One remote step.
    func placement(of step: VersionedStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// The room's lane.
    func lane(for payload: VersionedPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// No local steps.
    func runLocal(_ step: VersionedStep, _ payload: VersionedPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<VersionedStep, VersionedPayload>
    {
        .failed(.localFault)
    }

    /// Sends the text, marked with the build that sent it.
    func runRemote(_ step: VersionedStep, _ payload: VersionedPayload, trace: TraceID) async throws(RemoteFailure)
        -> String
    {
        try await server.send(txnId: payload.text, body: "\(payload.text) sent by version 2")
    }

    /// Done.
    func record(_ step: VersionedStep, _ response: String, _ payload: VersionedPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<VersionedStep, VersionedPayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: VersionedStep) -> RejectionMeaning {
        .failure
    }

    /// No read-back.
    func verify(_ step: VersionedStep, _ payload: VersionedPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Not observed.
    func isObserved(_ step: VersionedStep, _ payload: VersionedPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Resent.
    func resumption(of step: VersionedStep) -> Resumption<VersionedStep> {
        .resendCommittedBytes
    }
}

/// The same kind as a newer build ships it: version 3 adds `channel` (a gate the older build does not know). A payload
/// with no channel is written at version 2, which expresses it, so the older build still runs it.
struct VersionedKindV3: IntentKind {
    /// `test.versioned`.
    static let id = VersionedKind.id
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = VersionedStep.deliver
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// Versions 1 to 3.
    static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 3)

    /// The server.
    let server: FakeServer

    /// Version 1 has no priority (read as 0), versions 1 and 2 no channel.
    static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> VersionedPayloadV3 {
        switch version.value {
        case 1:
            return VersionedPayloadV3(
                room: try json.decode(RoomId.self, at: "room"), text: try json.decode(String.self, at: "text"), priority: 0, channel: nil)
        case 2:
            let earlier = try VersionedPayload(json: json)
            return VersionedPayloadV3(room: earlier.room, text: earlier.text, priority: earlier.priority, channel: nil)
        default:
            return try VersionedPayloadV3(json: json)
        }
    }

    /// One remote step.
    func placement(of step: VersionedStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// The room's lane.
    func lane(for payload: VersionedPayloadV3) -> Lane {
        .serial(.room(payload.room))
    }

    /// No local steps.
    func runLocal(_ step: VersionedStep, _ payload: VersionedPayloadV3, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<VersionedStep, VersionedPayloadV3>
    {
        .failed(.localFault)
    }

    /// Sends the text, marked with the build that sent it.
    func runRemote(_ step: VersionedStep, _ payload: VersionedPayloadV3, trace: TraceID) async throws(RemoteFailure)
        -> String
    {
        try await server.send(txnId: payload.text, body: "\(payload.text) sent by version 3 on \(payload.channel ?? "no channel")")
    }

    /// Done.
    func record(
        _ step: VersionedStep, _ response: String, _ payload: VersionedPayloadV3, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<VersionedStep, VersionedPayloadV3> {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: VersionedStep) -> RejectionMeaning {
        .failure
    }

    /// No read-back.
    func verify(_ step: VersionedStep, _ payload: VersionedPayloadV3, trace: TraceID) async
        -> VerificationOutcome<String>
    {
        .indeterminate(.localFault)
    }

    /// Not observed.
    func isObserved(_ step: VersionedStep, _ payload: VersionedPayloadV3, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Resent.
    func resumption(of step: VersionedStep) -> Resumption<VersionedStep> {
        .resendCommittedBytes
    }
}

/// The step of the versioned kinds.
enum VersionedStep: String, IntentStep {
    /// Deliver the text.
    case deliver
}

/// The version 2 payload.
struct VersionedPayload: IntentPayload {
    /// The room.
    let room: RoomId
    /// The text; also the transaction ID.
    let text: String
    /// The priority added in version 2.
    let priority: Int64

    /// A payload from its parts.
    init(room: RoomId, text: String, priority: Int64) {
        self.room = room
        self.text = text
        self.priority = priority
    }

    /// Decodes `{room, text, priority}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        text = try json.decode(String.self, at: "text")
        priority = try json.decode(Int64.self, at: "priority")
    }

    /// Encodes `{room, text, priority}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "text": .string(text), "priority": priority.jsonValue()]
    }
}

/// The version 3 payload.
struct VersionedPayloadV3: IntentPayload {
    /// The room.
    let room: RoomId
    /// The text; also the transaction ID.
    let text: String
    /// The priority.
    let priority: Int64
    /// The channel added in version 3; nil writes the payload at version 2.
    let channel: String?

    /// Version 2 without a channel, 3 with one.
    var writtenPayloadVersion: Int64? {
        channel == nil ? 2 : 3
    }

    /// A payload from its parts.
    init(room: RoomId, text: String, priority: Int64, channel: String?) {
        self.room = room
        self.text = text
        self.priority = priority
        self.channel = channel
    }

    /// Decodes `{room, text, priority, channel}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        text = try json.decode(String.self, at: "text")
        priority = try json.decode(Int64.self, at: "priority")
        channel = try json.decode(String.self, at: "channel")
    }

    /// Encodes `{room, text, priority, channel}`, without `channel` when there is none.
    func jsonValue() -> JSONValue {
        guard let channel else {
            return ["room": room.jsonValue(), "text": .string(text), "priority": priority.jsonValue()]
        }
        return ["room": room.jsonValue(), "text": .string(text), "priority": priority.jsonValue(), "channel": .string(channel)]
    }
}

/// The same kind as a newer build that wrote a payload at version 1 which version 1 cannot express: `{room}` with no text,
/// the mistake the per-payload versions must never make, so tests can show what an older engine does with it.
struct MiswrittenVersionedKind: IntentKind {
    /// `test.versioned`.
    static let id = VersionedKind.id
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = VersionedStep.deliver
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// Versions 1 to 3.
    static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 3)

    /// `{room}` at any version.
    static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> RoomOnlyPayload {
        RoomOnlyPayload(room: try json.decode(RoomId.self, at: "room"))
    }

    /// One remote step.
    func placement(of step: VersionedStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// The room's lane.
    func lane(for payload: RoomOnlyPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// No local steps.
    func runLocal(_ step: VersionedStep, _ payload: RoomOnlyPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<VersionedStep, RoomOnlyPayload>
    {
        .failed(.localFault)
    }

    /// Never sent: only the older engine meets these rows.
    func runRemote(_ step: VersionedStep, _ payload: RoomOnlyPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        throw .classified(.localFault)
    }

    /// Done.
    func record(_ step: VersionedStep, _ response: String, _ payload: RoomOnlyPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<VersionedStep, RoomOnlyPayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: VersionedStep) -> RejectionMeaning {
        .failure
    }

    /// No read-back.
    func verify(_ step: VersionedStep, _ payload: RoomOnlyPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Not observed.
    func isObserved(_ step: VersionedStep, _ payload: RoomOnlyPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Resent.
    func resumption(of step: VersionedStep) -> Resumption<VersionedStep> {
        .resendCommittedBytes
    }
}

/// `{room}`, claimed to be version 1.
struct RoomOnlyPayload: IntentPayload {
    /// The room.
    let room: RoomId

    /// Version 1, which cannot express it (version 1 needs a text).
    var writtenPayloadVersion: Int64? {
        1
    }

    /// A payload in `room`.
    init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{room}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{room}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

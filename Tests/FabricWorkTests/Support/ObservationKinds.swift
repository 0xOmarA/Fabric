import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// A join shaped like DC's `sync.membership` (DC 12.1): one effect-idempotent `POST`, then the effect must
/// appear in the store before a 30 s deadline (here the test effects table stands in for the synced
/// membership), and the read-back decides at the deadline (C50).
struct JoinKind: IntentKind {
    /// `test.join`.
    static let id = IntentKindID("test.join")
    /// The observation deadline.
    static let deadline = Duration.seconds(30)
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = JoinStep.join
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The server.
    let server: FakeServer

    /// One remote step completed by observation.
    func placement(of step: JoinStep) -> StepPlacement {
        .remote(.idempotent, .observation(deadline: Self.deadline))
    }

    /// The room's lane.
    func lane(for payload: RoomPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// No local steps.
    func runLocal(_ step: JoinStep, _ payload: RoomPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<JoinStep, RoomPayload>
    {
        .failed(.localFault)
    }

    /// `POST /join`.
    func runRemote(_ step: JoinStep, _ payload: RoomPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await server.join(room: payload.room.rawValue)
    }

    /// The response does not prove the store shows the join: wait for it.
    func record(_ step: JoinStep, _ response: String, _ payload: RoomPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<JoinStep, RoomPayload>
    {
        .awaitObservation(.join, payload)
    }

    /// "Already joined" is done.
    func interpret(_ rejection: ErrorCode, at step: JoinStep) -> RejectionMeaning {
        rejection.rawValue == "M_ALREADY_JOINED" ? .alreadyDone : .failure
    }

    /// Asks the server whether the user is joined.
    func verify(_ step: JoinStep, _ payload: RoomPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await server.joined.contains(payload.room.rawValue) ? .present(payload.room.rawValue) : .absent
    }

    /// The store shows the join once the effects table holds it.
    func isObserved(_ step: JoinStep, _ payload: RoomPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try snapshot.query(EffectQuery.count, TestEffects.joined(payload.room)).first == 1 ? .observed : .notYet
    }

    /// Re-checked when the room's membership changes.
    func watchedChanges(for step: JoinStep, _ payload: RoomPayload) -> ObservationWatch {
        .changes([WatchedChange(kind: .membership, scope: .room(payload.room))])
    }

    /// Joins are effect-idempotent.
    func resumption(of step: JoinStep) -> Resumption<JoinStep> {
        .resendCommittedBytes
    }
}

/// The step of `JoinKind`.
enum JoinStep: String, IntentStep {
    /// Join.
    case join
}

/// The test schema module: a table of named effects that stands in for synced state.
enum TestEffectsModule: SchemaModule {
    /// `worktest`.
    static let id = SchemaModuleID("worktest")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The effects table.
    static let creation: [StaticString] = ["CREATE TABLE effect (name TEXT PRIMARY KEY) STRICT, WITHOUT ROWID"]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// Named effects.
enum TestEffects {
    /// The effect of joining a room.
    static func joined(_ room: RoomId) -> String {
        "joined:\(room.rawValue)"
    }

    /// Records an effect as sync would, marking the room's membership.
    static func record(_ name: String, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(EffectStatement.insert, name, effect: .changes([.membership: [.room(room)]]))
    }
}

/// Inserts an effect.
enum EffectStatement: StoreStatement {
    /// The insert.
    case insert

    /// The name.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "INSERT INTO effect (name) VALUES (?) ON CONFLICT DO NOTHING" }
    /// The test module.
    var module: SchemaModuleID { TestEffectsModule.id }
}

/// Counts an effect.
enum EffectQuery: StoreQuery {
    /// 0 or 1.
    case count

    /// The name.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM effect WHERE name = ?" }
    /// The test module.
    var module: SchemaModuleID { TestEffectsModule.id }
}

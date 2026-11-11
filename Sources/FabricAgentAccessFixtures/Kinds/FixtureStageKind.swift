internal import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The test-only local kind `fixture.access.stage` (agent access 7.7, 6.3; CR-W12-113): what `fixture_upload` staged and
/// prepared without sending it. Its registered success, `{digest, size, width?, height?, thumbnail_size?}`, is a shape no
/// production kind has, so it proves that a kind's success is its own type and that a tool's `outcome(of:)` reads it
/// back with `result(as:)`. Its intent records the prepared file's facts in one local step and succeeds; the success is
/// rebuilt from the intent's final state. Registered only by `FabricHost --registrations fixtures`.
package struct FixtureStageCommand: CommandPayload, Hashable {
    /// `fixture.access.stage`.
    package static let kind = CommandKindID("fixture.access.stage")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The prepared file's facts.
    package let facts: FixtureStageSuccess

    /// A staging of `facts`.
    package init(facts: FixtureStageSuccess) {
        self.facts = facts
    }

    /// Decodes the facts.
    package init(json: JSONView) throws(JSONDecodingError) {
        facts = try FixtureStageSuccess(json: json)
    }

    /// Encodes the facts.
    package func jsonValue() -> JSONValue {
        facts.jsonValue()
    }
}

/// A staged file's facts: the SHA-256 of its staged ciphertext (unpadded base64, as an attachment's `hashes.sha256`),
/// its size in bytes, an image's width and height, and its thumbnail's size when one was made.
package struct FixtureStageSuccess: KindSuccess, Hashable {
    /// The staged ciphertext's SHA-256.
    package let digest: String
    /// The prepared file's size in bytes.
    package let size: Int64
    /// An image's width in pixels.
    package let width: Int64?
    /// An image's height in pixels.
    package let height: Int64?
    /// The thumbnail's size in bytes, when one was made.
    package let thumbnailSize: Int64?

    /// Facts from their parts.
    package init(digest: String, size: Int64, width: Int64?, height: Int64?, thumbnailSize: Int64?) {
        self.digest = digest
        self.size = size
        self.width = width
        self.height = height
        self.thumbnailSize = thumbnailSize
    }

    /// Decodes `{"digest", "size", "width"?, "height"?, "thumbnail_size"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        digest = try json.decode(String.self, at: "digest")
        size = try json.decode(Int64.self, at: "size")
        width = try json.decodeIfPresent(Int64.self, at: "width")
        height = try json.decodeIfPresent(Int64.self, at: "height")
        thumbnailSize = try json.decodeIfPresent(Int64.self, at: "thumbnail_size")
    }

    /// Encodes `{"digest", "size", "width"?, "height"?, "thumbnail_size"?}`.
    package func jsonValue() -> JSONValue {
        var members = [JSONObject.Member(key: "digest", value: .string(digest)), JSONObject.Member(key: "size", value: .number(JSONNumber(size)))]
        for (key, value) in [("width", width), ("height", height), ("thumbnail_size", thumbnailSize)] {
            if let value {
                members.append(JSONObject.Member(key: JSONKey(key), value: .number(JSONNumber(value))))
            }
        }
        return .object(JSONObject(members: members))
    }
}

/// The kind's registration (agent access 6.3): class `converse`, its own success type.
extension FixtureStageCommand: RegisteredCommandPayload {
    /// The staged file's facts.
    package typealias Success = FixtureStageSuccess

    /// It acts in `converse`, the class that takes files.
    package var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The user is shown a fixture staging.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Stage a fixture file"))], stepLine: .none)
    }

    /// A plan, a step or a raised submission.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// It cannot fail on its own.
    package static let failureReasons: [KindFailureReason] = []
    /// It never waits.
    package static let waits: [RegisteredWait] = []
    /// It is only withdrawn while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// The intent decides.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> KindReading<FixtureStageSuccess>
    {
        .followIntent
    }

    /// The facts the intent's final state recorded.
    package static func reading(
        afterIntentOf command: CommandID, payload: FixtureStageCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FinishedReading<FixtureStageSuccess> {
        guard case .succeeded(let final) = after, final.kind == FixtureStageKind.id, let facts = try? FixtureStageSuccess(json: final.state.root) else {
            return .unknown
        }
        return .succeeded(facts)
    }

    /// Any reason as it is.
    package static func failure(of reason: TerminalReason, payload: FixtureStageCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        .shared
    }

    /// The fixed preview.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .preview(CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Stage a fixture file"))], stepLine: .none))
    }
}

/// The steps of a staging: one.
enum FixtureStagePhase: String, IntentStep {
    /// Records the facts.
    case record
}

/// The intent kind of `fixture.access.stage`: one local step that succeeds with the facts as its final state.
struct FixtureStageKind: IntentKind {
    /// `fixture.access.stage`.
    static let id = IntentKindID("fixture.access.stage")
    /// The user sees it.
    static let profile = RetryProfile.userVisible
    /// Records at once.
    static let initialStep = FixtureStagePhase.record
    /// It never waits for the user.
    static let userParking = UserParking.never
    /// The independent lane.
    static let permittedLanes: Set<LaneKind> = [.independent]
    /// One encoding so far.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// Local.
    func placement(of step: FixtureStagePhase) -> StepPlacement {
        .local(.ordinary)
    }

    /// Independent.
    func lane(for payload: FixtureStageSuccess) -> Lane {
        .independent
    }

    /// Succeeds.
    func runLocal(_ step: FixtureStagePhase, _ payload: FixtureStageSuccess, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<FixtureStagePhase, FixtureStageSuccess>
    {
        .succeeded
    }

    /// Never called: the kind has no remote step.
    func runRemote(_ step: FixtureStagePhase, _ payload: FixtureStageSuccess, trace: TraceID) async throws(RemoteFailure) -> FixtureStageSuccess {
        throw .classified(.localFault)
    }

    /// Never called.
    func record(_ step: FixtureStagePhase, _ response: FixtureStageSuccess, _ payload: FixtureStageSuccess, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<FixtureStagePhase, FixtureStageSuccess>
    {
        .succeeded
    }

    /// Never called.
    func interpret(_ rejection: ErrorCode, at step: FixtureStagePhase) -> RejectionMeaning {
        .failure
    }

    /// Never called.
    func verify(_ step: FixtureStagePhase, _ payload: FixtureStageSuccess, trace: TraceID) async -> VerificationOutcome<FixtureStageSuccess> {
        .absent
    }

    /// Never awaited.
    func isObserved(_ step: FixtureStagePhase, _ payload: FixtureStageSuccess, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ObservationState
    {
        .observed
    }

    /// Never remote.
    func resumption(of step: FixtureStagePhase) -> Resumption<FixtureStagePhase> {
        .resendCommittedBytes
    }
}

/// The facts are the intent's payload.
extension FixtureStageSuccess: IntentPayload {}

/// Imports a `fixture.access.stage` command as one intent of its kind.
struct FixtureStageHandler: CommandHandler {
    /// The command.
    typealias Payload = FixtureStageCommand

    /// Creates the intent.
    let creator: IntentCreator

    /// One intent, with the facts as its payload.
    func handle(_ command: ImportedCommand<FixtureStageCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<FixtureStageKind>(command: command.context, payload: command.payload.facts), in: &txn)
    }
}

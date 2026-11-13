package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// Shares a session's late keys (`e2ee.completeShares`, EI 1.17, 1.18): once the claims or the device-list
/// query a send stopped waiting for have completed an attempt, devices that got an `m.no_olm` notice and now
/// have an Olm session receive the key from their original first index, and deferred recipients whose list
/// arrived receive it from the index recorded for them. The room and other rooms never waited on the slow
/// server (C31); only those devices did.
///
/// One local step, `share`, runs after its `mustAttemptFirst` dependencies: it re-reads the room's facts and
/// the session's rows, and does nothing when the session is no longer the room's active one (the next
/// `prepareShares` rotates and shares the new one), when the policy now blocks sends, or when nothing is due.
/// Devices it claims one-time keys for get `m.no_olm` and another completion that runs once those claims recorded
/// their answer, as a send queues one after its own claims; a deferred recipient's list that arrives later wakes one
/// too (`DeferredShareWake`).
/// Devices still without a session stay at `m.no_olm` and are claimed again by a later send after the hour
/// (EI 1.15). The step never creates or rotates a session; a recipient that no longer qualifies marks the session
/// retiring, as any trigger does (EI 1.19).
///
/// ```swift
/// try kinds.register(CompleteSharesKind(context: context, creator: IntentCreator(kinds: kinds)))
/// ```
package struct CompleteSharesKind: IntentKind {
    /// `e2ee.completeShares`.
    package static let id = IntentKindID("e2ee.completeShares")
    /// Late keys must eventually go out.
    package static let profile = RetryProfile.mustSucceed
    /// The only step.
    package static let initialStep = CompleteSharesStep.share
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// What the step reads and shares with the encryption service.
    private let context: EncryptionContext
    /// Creates the to-device and claim intents; its registry holds `SendToDeviceKind`, `ClaimKeysKind` and
    /// `QueryKeysKind`.
    private let creator: IntentCreator

    /// A kind over `context`, creating intents through `creator`.
    package init(context: EncryptionContext, creator: IntentCreator) {
        self.context = context
        self.creator = creator
    }

    /// Local.
    package func placement(of step: CompleteSharesStep) -> StepPlacement {
        .local(.ordinary)
    }

    /// Independent of every other intent.
    package func lane(for payload: CompleteSharesPayload) -> Lane {
        .independent
    }

    /// Shares what is due.
    package func runLocal(_ step: CompleteSharesStep, _ payload: CompleteSharesPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<CompleteSharesStep, CompleteSharesPayload>
    {
        try ShareCompletion(context: context, creator: creator).complete(
            room: payload.room, session: payload.session, purpose: payload.purpose, in: &txn)
        return .succeeded
    }

    /// No remote step.
    package func runRemote(_ step: CompleteSharesStep, _ payload: CompleteSharesPayload, trace: TraceID) async throws(RemoteFailure)
        -> CompletedShares
    {
        throw .classified(.localFault)
    }

    /// No remote step.
    package func record(
        _ step: CompleteSharesStep, _ response: CompletedShares, _ payload: CompleteSharesPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<CompleteSharesStep, CompleteSharesPayload> {
        .failed(.localFault)
    }

    /// No request is ever rejected.
    package func interpret(_ rejection: ErrorCode, at step: CompleteSharesStep) -> RejectionMeaning {
        .failure
    }

    /// No read-back.
    package func verify(_ step: CompleteSharesStep, _ payload: CompleteSharesPayload, trace: TraceID) async
        -> VerificationOutcome<CompletedShares>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: CompleteSharesStep, _ payload: CompleteSharesPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// No remote step to resume.
    package func resumption(of step: CompleteSharesStep) -> Resumption<CompleteSharesStep> {
        .resendCommittedBytes
    }
}

/// The steps of `e2ee.completeShares`.
package enum CompleteSharesStep: String, IntentStep {
    /// Shares the late keys (local).
    case share
}

/// The response type of a kind without remote steps.
package struct CompletedShares: Sendable, Equatable {
    /// No response exists.
    package init() {}
}

/// The persisted state of one `e2ee.completeShares` intent: the room, the session whose late keys it shares and
/// the purpose its shares were prepared for.
///
/// JSON form `{"room": id, "session": id, "purpose": {"kind": "room"}}` or with
/// `{"kind": "verification", "peer": id}`.
package struct CompleteSharesPayload: IntentPayload {
    /// The room.
    package let room: RoomId
    /// The session.
    package let session: FabricCore.MegolmSessionId
    /// The purpose.
    package let purpose: SendPurpose

    /// A payload from its parts.
    package init(room: RoomId, session: FabricCore.MegolmSessionId, purpose: SendPurpose) {
        self.room = room
        self.session = session
        self.purpose = purpose
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        session = try json.decode(FabricCore.MegolmSessionId.self, at: "session")
        let purpose = try json.member("purpose")
        switch try purpose.decode(String.self, at: "kind") {
        case "room": self.purpose = .roomEvent
        case "verification": self.purpose = .verification(peer: try purpose.decode(UserId.self, at: "peer"))
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.completeShares.purpose")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let purpose: JSONValue =
            switch self.purpose {
            case .roomEvent: ["kind": "room"]
            case .verification(let peer): ["kind": "verification", "peer": peer.jsonValue()]
            }
        return ["room": room.jsonValue(), "session": session.jsonValue(), "purpose": purpose]
    }
}

/// The work of one share completion.
struct ShareCompletion {
    /// The facts, policy, clocks and wait registry.
    let context: EncryptionContext
    /// Creates the intents.
    let creator: IntentCreator

    /// Shares the late keys of `session` in `room`, if it is still the room's active session.
    func complete(room: RoomId, session: FabricCore.MegolmSessionId, purpose: SendPurpose, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .met(let inputs) = try SharePrerequisites(context: context).check(room: room, purpose: purpose, in: &txn),
            case .interned(let nid) = try txn.lookup(room),
            case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn), stored.retirement == .active,
            try SessionText.of(stored.sessionId) == session
        else {
            Log.crypto.info("share completion found nothing to do: the session was replaced or sends wait")
            return
        }
        let lists = try DeviceListReadiness(tracker: DeviceTracker(creator: creator)).check(inputs.users, now: inputs.now, in: &txn)
        let plan = try SharePlanner(own: context.device).plan(
            inputs.users, purpose: purpose, policy: inputs.policy, unsettled: lists.unsettled, in: txn)
        let rows = try KeyShareStore.rows(of: session, in: txn)
        if case .rotate(let trigger) = ShareReconciler.rotation(rows: rows, plan: plan, purpose: purpose) {
            Log.crypto.notice("share completion marks the room's session retiring: \(trigger.name, privacy: .public)")
            try OutboundMegolmStore.markRetiring(room: nid, in: &txn)
            return
        }
        let sharing = SessionSharing(context: context, creator: creator)
        let share = try sharing.shareContext(of: stored, room: room)
        let newDeferred = try ShareReconciler.reconcile(
            share, plan: plan, rows: rows, deferred: try DeferredRecipientStore.recipients(of: session, in: txn), in: &txn)
        try sharing.noticeDeferred(newDeferred, context: share, ownCurve: inputs.own.curve25519, in: &txn)
        let needs = try sharing.claimNeeds(try KeyShareStore.rows(of: session, in: txn), plan: plan, in: txn)
        let claims = try sharing.claim(needs.missing + needs.retrying, in: &txn)
        try sharing.deferToSession(needs.missing, context: share, in: &txn)
        // The devices just claimed for got `m.no_olm`; their key follows once a claim recorded its answer, as after a send.
        try sharing.scheduleCompletion(room: room, session: session, purpose: purpose, after: try sharing.live(claims, in: txn), in: &txn)
        try ShareDistribution(creator: creator).distribute(stored, room: room, plan: plan, ownCurve: inputs.own.curve25519, in: &txn)
    }
}

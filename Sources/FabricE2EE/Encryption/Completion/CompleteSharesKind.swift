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
/// Devices still without a session stay at `m.no_olm`: their claim asks again at its own pace while a key owes them a
/// share, and a channel it opens wakes a completion (`OwedShareWake`); a later send also claims them after the hour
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

    /// Shares the late keys of `session` in `room`: the room's active session, then every replaced session of the room
    /// kept for devices it still owes (`RetiredOutboundStore`, the audit's A-1); or, when `session` is itself such a
    /// replaced session, every session of the room that owes a key, the current one first.
    func complete(room: RoomId, session: FabricCore.MegolmSessionId, purpose: SendPurpose, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .met(let inputs) = try SharePrerequisites(context: context).check(room: room, purpose: purpose, in: &txn),
            case .interned(let nid) = try txn.lookup(room)
        else {
            Log.crypto.info("share completion found nothing to do: sends wait")
            return
        }
        if case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn), stored.retirement == .active,
            try SessionText.of(stored.sessionId) == session
        {
            try completeActive(stored, nid: nid, room: room, session: session, purpose: purpose, inputs: inputs, in: &txn)
            for retired in try RetiredOutboundStore.sessions(of: nid, in: txn) {
                if case .found(let kept) = try RetiredOutboundStore.session(retired.session, in: txn) {
                    try completeRetired(kept, room: room, session: retired.session, inputs: inputs, in: &txn)
                }
            }
            return
        }
        guard case .found = try RetiredOutboundStore.session(session, in: txn) else {
            Log.crypto.info("share completion found nothing to do: the session was replaced and owes no one")
            return
        }
        // A completion of a replaced session serves every session of the room that owes a key: the claim it followed
        // may be the only one a device's channel came from, and the room's current session owes that device too.
        if case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn), stored.retirement == .active {
            try completeActive(stored, nid: nid, room: room, session: try SessionText.of(stored.sessionId), purpose: .roomEvent, inputs: inputs, in: &txn)
        }
        for retired in try RetiredOutboundStore.sessions(of: nid, in: txn) {
            if case .found(let kept) = try RetiredOutboundStore.session(retired.session, in: txn) {
                try completeRetired(kept, room: room, session: retired.session, inputs: inputs, in: &txn)
            }
        }
    }

    /// The room's active session's late keys.
    private func completeActive(
        _ stored: StoredOutboundSession, nid: RoomNid, room: RoomId, session: FabricCore.MegolmSessionId, purpose: SendPurpose,
        inputs: ShareInputs, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let lists = try DeviceListReadiness(tracker: DeviceTracker(creator: creator)).check(inputs.users, now: inputs.now, in: &txn)
        let plan = try SharePlanner(own: context.device).plan(
            inputs.users, purpose: purpose, policy: inputs.policy, unsettled: lists.unsettled, in: txn)
        let rows = try KeyShareStore.rows(of: session, in: txn)
        if case .rotate(let trigger) = ShareReconciler.rotation(rows: rows, plan: plan, purpose: purpose) {
            Log.crypto.notice("share completion marks the room's session retiring: \(trigger.name, privacy: .public)")
            try OutboundMegolmStore.markRetiring(room: nid, in: &txn)
            return
        }
        try share(stored, room: room, session: session, purpose: purpose, plan: plan, rows: rows, inputs: inputs, in: &txn)
    }

    /// A replaced session's late keys, to exactly the devices it still owes, or refused as unverified, that qualify now (never
    /// to anyone who joined or became a recipient after it was replaced), each from its recorded index; once it owes no one (every owed share
    /// is encrypted into its to-device request, or dropped because its device no longer qualifies) and refuses no device that
    /// may still qualify (only within a week of its creation, `ShareContext.reach`), it is discarded; a session kept only
    /// for refused devices goes at `RetiredOutboundStore.bound`.
    private func completeRetired(
        _ stored: StoredOutboundSession, room: RoomId, session: FabricCore.MegolmSessionId, inputs: ShareInputs, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let rows = try KeyShareStore.rows(of: session, in: txn)
        let deferred = try DeferredRecipientStore.recipients(of: session, in: txn)
        // A refused device is owed this session only while it reaches back (a week from its creation, EI 1.18).
        let reaches = ShareContext.reaches(createdAt: stored.createdAt, now: context.homeserverClock.now())
        let owed = Set(rows.filter { $0.progress.isOwed || ($0.progress.mayCatchUp && reaches) }.map { OwedDevice(user: $0.user, device: $0.device) })
        let deferredUsers = Set(deferred.map(\.user))
        if !owed.isEmpty || !deferredUsers.isEmpty {
            let lists = try DeviceListReadiness(tracker: DeviceTracker(creator: creator)).check(inputs.users, now: inputs.now, in: &txn)
            let full = try SharePlanner(own: context.device).plan(
                inputs.users, purpose: .roomEvent, policy: inputs.policy, unsettled: lists.unsettled, in: txn)
            let plan = SharePlan(
                devices: full.devices.filter { owed.contains(OwedDevice(user: $0.user.nid, device: $0.device.id)) || deferredUsers.contains($0.user.nid) },
                deferred: full.deferred.filter { deferredUsers.contains($0.nid) })
            try share(stored, room: room, session: session, purpose: .roomEvent, plan: plan, rows: rows, inputs: inputs, in: &txn)
        }
        // A share `encrypted` already carries its ciphertext in its own to-device request, which goes out by the outbox's
        // retries without this session; only a share still `pending`, or waiting on `m.no_olm`, needs the session.
        let left = try KeyShareStore.rows(of: session, in: txn)
        let owesStill = left.contains { $0.progress.isOwed || ($0.progress.mayCatchUp && reaches) }
        // A session sent to some device stays for the week `RetiredOutboundStore.bound` keeps it: that device may ask for
        // its key again (its channel broke, or it lost the key) and gets it from where it began.
        let givenWithinReach = reaches && left.contains(where: \.progress.wasGiven)
        if !owesStill, !givenWithinReach, try DeferredRecipientStore.recipients(of: session, in: txn).isEmpty {
            Log.crypto.info("a retired outbound session owes no one any more and is discarded")
            try RetiredOutboundStore.discard(session, room: room, in: &txn)
        }
    }

    /// Reconciles, claims and distributes `stored`'s shares for `plan`.
    private func share(
        _ stored: StoredOutboundSession, room: RoomId, session: FabricCore.MegolmSessionId, purpose: SendPurpose, plan: SharePlan,
        rows: [KeyShareRow], inputs: ShareInputs, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let sharing = SessionSharing(context: context, creator: creator)
        let share = try sharing.shareContext(of: stored, room: room)
        let newDeferred = try ShareReconciler.reconcile(
            share, plan: plan, rows: rows, deferred: try DeferredRecipientStore.recipients(of: session, in: txn), in: &txn)
        let knownUsers = Set(plan.devices.map { $0.user.nid })
        let unlisted = newDeferred.filter { !knownUsers.contains($0.nid) && $0.id != context.device.user }
        try sharing.noticeDeferred(unlisted, context: share, ownCurve: inputs.own.curve25519, in: &txn)
        let needs = try sharing.claimNeeds(try KeyShareStore.rows(of: session, in: txn), plan: plan, in: txn)
        let claims = try sharing.claim(needs.missing + needs.retrying, in: &txn)
        try sharing.deferToSession(needs.missing, context: share, in: &txn)
        // The devices just claimed for got `m.no_olm`; their key follows once a claim recorded its answer, as after a send.
        try sharing.scheduleCompletion(room: room, session: session, purpose: purpose, after: try sharing.live(claims, in: txn), in: &txn)
        try ShareDistribution(creator: creator).distribute(stored, room: room, plan: plan, ownCurve: inputs.own.curve25519, in: &txn)
    }
}

/// A device of a user, as a set member.
private struct OwedDevice: Hashable {
    /// The owner.
    let user: UserNid
    /// The device.
    let device: DeviceId
}

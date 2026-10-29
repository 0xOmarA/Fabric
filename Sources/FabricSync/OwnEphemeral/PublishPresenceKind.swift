package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// Publishes the presence the user chose for the account (DC 12.1 `sync.presence`, `presence.yaml`, `presence.md`).
///
/// Steps: `prepare` (local, freezing) reads the newest choice from `presence_outbox` and freezes it with its
/// revision; `send` issues `PUT /presence/{userId}/status`, value-idempotent; recording acknowledges the revision and
/// goes back to `prepare` when the user chose again meanwhile, so one pending intent always ends at the latest
/// choice. The choice also rides on every `/sync` of the app as `set_presence` (DC 6.3 step 2), so this request only
/// makes a change visible before the next poll. Independent lane, `bestEffort`; a request that fails for good is
/// dropped like a typing notice (`failing`), since the next poll carries the choice anyway.
///
/// ```swift
/// var kinds = IntentKindRegistry()
/// try kinds.register(PublishPresenceKind(account: account, accountKey: key, sender: coordinator))
/// ```
package struct PublishPresenceKind: IntentKind {
    /// `sync.presence`.
    package static let id = IntentKindID("sync.presence")
    /// Presence is best effort.
    package static let profile = RetryProfile.bestEffort
    /// The first step.
    package static let initialStep = PublishPresenceStep.prepare
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent only.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The account's user.
    private let account: UserId
    /// The account the requests are sent for.
    private let accountKey: AccountKey
    /// The request coordinator.
    private let sender: any RequestSender

    /// A kind sending for `account` through `sender`.
    package init(account: UserId, accountKey: AccountKey, sender: any RequestSender) {
        self.account = account
        self.accountKey = accountKey
        self.sender = sender
    }

    /// `prepare` freezes; `send` is one value-idempotent request.
    package func placement(of step: PublishPresenceStep) -> StepPlacement {
        switch step {
        case .prepare: .local(.freezesRequest)
        case .send: .remote(.idempotent, .response)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: PublishPresencePayload) -> Lane {
        .independent
    }

    /// Freezes the newest choice; no choice, or one already acknowledged, ends the intent without a request.
    package func runLocal(_ step: PublishPresenceStep, _ payload: PublishPresencePayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<PublishPresenceStep, PublishPresencePayload>
    {
        guard case .prepare = step else {
            return .failed(.localFault)
        }
        guard let current = try PresenceOutbox.row(in: txn), case .newerDesired = current.row.progress else {
            return .succeeded
        }
        return .next(
            .send,
            PublishPresencePayload(
                request: .frozen(FrozenPresence(presence: current.row.desired, status: current.status, revision: current.row.revision))))
    }

    /// Issues the frozen request.
    package func runRemote(_ step: PublishPresenceStep, _ payload: PublishPresencePayload, trace: TraceID) async throws(RemoteFailure)
        -> SentPresence
    {
        guard case .send = step, case .frozen(let frozen) = payload.request else {
            throw .classified(.localFault)
        }
        let presence: SetPresenceRequestPresence =
            switch frozen.presence {
            case .online: .online
            case .unavailable: .unavailable
            case .offline: .offline
            }
        do {
            _ = try await sender.send(
                SetPresence(userId: account, request: SetPresenceRequest(presence: presence, statusMsg: frozen.status.sent)), scope: .account(accountKey),
                options: SendOptions(trace: trace))
        } catch {
            throw RemoteFailure(error)
        }
        return SentPresence()
    }

    /// Acknowledges the frozen revision; a newer choice sends again.
    package func record(
        _ step: PublishPresenceStep, _ response: SentPresence, _ payload: PublishPresencePayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<PublishPresenceStep, PublishPresencePayload> {
        guard case .frozen(let frozen) = payload.request else {
            return .failed(.localFault)
        }
        try PresenceOutbox.acknowledge(frozen.revision, in: &txn)
        switch try PresenceOutbox.row(in: txn)?.row.progress ?? .upToDate {
        case .upToDate: return .succeeded
        case .newerDesired: return .next(.prepare, PublishPresencePayload(request: .notFrozen))
        }
    }

    /// Every definitive rejection is a failure; the next choice queues a new intent.
    package func interpret(_ rejection: ErrorCode, at step: PublishPresenceStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the response proves the effect and the request is idempotent.
    package func verify(_ step: PublishPresenceStep, _ payload: PublishPresencePayload, trace: TraceID) async
        -> VerificationOutcome<SentPresence>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: PublishPresenceStep, _ payload: PublishPresencePayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The same bytes again: publishing a choice twice is harmless.
    package func resumption(of step: PublishPresenceStep) -> Resumption<PublishPresenceStep> {
        .resendCommittedBytes
    }

    /// A presence request that failed for good is dropped: `bestEffort` work is never surfaced (backbone 4.6) and the
    /// app's next `/sync` carries the choice as `set_presence`.
    package func failing(_ payload: PublishPresencePayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        .handledByOwner(discarding: [])
    }
}

/// The persisted state of the `sync.presence` intent: once `prepare` ran, the choice and revision it froze.
///
/// JSON form `{}` or `{"frozen": {"presence": name, "status"?: text, "revision": n}}`.
package struct PublishPresencePayload: IntentPayload {
    /// The frozen request, after `prepare`.
    package let request: PresenceRequest

    /// A payload from its request.
    package init(request: PresenceRequest) {
        self.request = request
    }

    /// The idempotency key: one live intent per account (DC 12.1 "coalesced").
    static var key: IdempotencyKey {
        IdempotencyKey(kind: PublishPresenceKind.id, naturalText: "presence")
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        request = try json.decodeIfPresent(FrozenPresence.self, at: "frozen").map(PresenceRequest.frozen) ?? .notFrozen
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch request {
        case .notFrozen: .object(JSONObject())
        case .frozen(let frozen): ["frozen": frozen.jsonValue()]
        }
    }
}

/// Whether the presence intent has frozen its request.
package enum PresenceRequest: Sendable, Hashable {
    /// Not yet: `prepare` reads the newest choice.
    case notFrozen
    /// The request `send` issues.
    case frozen(FrozenPresence)
}

/// The exact choice a presence request sends, with the outbox revision it was read at.
package struct FrozenPresence: Sendable, Hashable, JSONCodable {
    /// The choice.
    package let presence: OwnPresence
    /// What it does to the status message.
    package let status: PresenceStatusChoice
    /// The revision of `presence_outbox` it was read at.
    package let revision: OutboxRevision

    /// A frozen choice from its parts.
    package init(presence: OwnPresence, status: PresenceStatusChoice, revision: OutboxRevision) {
        self.presence = presence
        self.status = status
        self.revision = revision
    }

    /// Decodes `{"presence": name, "status"?: text, "revision": n}`; a payload frozen before the status existed leaves
    /// the message.
    package init(json: JSONView) throws(JSONDecodingError) {
        presence = try json.decode(OwnPresence.self, at: "presence")
        status = try PresenceStatusChoice(sent: try json.decodeIfPresent(String.self, at: "status"))
        revision = OutboxRevision(try json.decode(Int64.self, at: "revision"))
    }

    /// Encodes `{"presence": name, "status"?: text, "revision": n}`.
    package func jsonValue() -> JSONValue {
        switch status.sent {
        case .some(let text): ["presence": presence.jsonValue(), "status": .string(text), "revision": revision.value.jsonValue()]
        case .none: ["presence": presence.jsonValue(), "revision": revision.value.jsonValue()]
        }
    }
}

/// The steps of `sync.presence`.
package enum PublishPresenceStep: String, IntentStep {
    /// Freeze the request for the current choice (local).
    case prepare
    /// Send it (remote, value-idempotent).
    case send
}

/// What the server answered: the choice is published.
package struct SentPresence: Sendable, Equatable {
    /// An acknowledgement.
    package init() {}
}

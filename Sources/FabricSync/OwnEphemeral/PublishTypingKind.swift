package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// Sends the user's typing state of one room (DC 12.1 `sync.typing`, `typing.yaml`, `typing_notifications.md`).
///
/// Steps: `prepare` (local, freezing) reads the room's newest desired state from `typing_outbox` and freezes it with
/// its revision; `send` issues `PUT /rooms/{roomId}/typing/{userId}`, value-idempotent, with a 10 s server timeout
/// while typing; recording acknowledges the revision and goes back to `prepare` when the user changed the state
/// meanwhile, so the states queued for a room while the owner was busy or offline end in one request carrying the
/// latest; a retry prepares again, so it carries the newest state too. The lane is independent, so a stuck message send
/// never delays it, and the profile is `bestEffort`: a
/// typing notice that cannot be sent is not worth surfacing, and one that fails for good is dropped
/// (`failing` answers `.handledByOwner`, so no failed row waits for a Retry nobody is shown); the next state the
/// composer announces queues a new intent.
///
/// ```swift
/// var kinds = IntentKindRegistry()
/// try kinds.register(PublishTypingKind(account: account, accountKey: key, sender: coordinator))
/// ```
package struct PublishTypingKind: IntentKind {
    /// `sync.typing`.
    package static let id = IntentKindID("sync.typing")
    /// Typing is best effort.
    package static let profile = RetryProfile.bestEffort
    /// The first step.
    package static let initialStep = PublishTypingStep.prepare
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent only.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// A typing notice is dropped once its newest state is five seconds old, and never sent after a quit or a crash: a
    /// "typing" shown late would say the person is typing when they are not (audit row 9).
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.typing
    }
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// How long the server shows the user as typing after a `typing: true`, in the wire's milliseconds (DC 12.1).
    package static let serverTimeoutMilliseconds: Int64 = 10_000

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
    package func placement(of step: PublishTypingStep) -> StepPlacement {
        switch step {
        case .prepare: .local(.freezesRequest)
        case .send: .remote(.idempotent, .response)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: PublishTypingPayload) -> Lane {
        .independent
    }

    /// Freezes the room's newest desired state; a room without a row, or whose newest revision is already
    /// acknowledged, ends the intent without a request.
    package func runLocal(_ step: PublishTypingStep, _ payload: PublishTypingPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<PublishTypingStep, PublishTypingPayload>
    {
        guard case .prepare = step else {
            return .failed(.localFault)
        }
        guard case .interned(let room) = try txn.lookup(payload.room), let row = try TypingOutbox.row(room: room, in: txn),
            case .newerDesired = row.progress
        else {
            return .succeeded
        }
        return .next(.send, payload.freezing(FrozenTyping(typing: row.desired, revision: row.revision)))
    }

    /// Issues the frozen request.
    package func runRemote(_ step: PublishTypingStep, _ payload: PublishTypingPayload, trace: TraceID) async throws(RemoteFailure)
        -> SentTyping
    {
        guard case .send = step, case .frozen(let frozen) = payload.request else {
            throw .classified(.localFault)
        }
        let request: SetTypingRequest =
            switch frozen.typing {
            case .typing: SetTypingRequest(typing: true, timeout: Self.serverTimeoutMilliseconds)
            case .stopped: SetTypingRequest(typing: false)
            }
        do {
            _ = try await sender.send(
                SetTyping(userId: account, roomId: payload.room, request: request), scope: .account(accountKey), options: SendOptions(trace: trace))
        } catch {
            throw RemoteFailure(error)
        }
        return SentTyping()
    }

    /// Acknowledges the frozen revision; a newer desired state sends again.
    package func record(_ step: PublishTypingStep, _ response: SentTyping, _ payload: PublishTypingPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<PublishTypingStep, PublishTypingPayload>
    {
        guard case .frozen(let frozen) = payload.request else {
            return .failed(.localFault)
        }
        guard case .interned(let room) = try txn.lookup(payload.room) else {
            return .succeeded
        }
        try TypingOutbox.acknowledge(frozen.revision, room: room, in: &txn)
        switch try TypingOutbox.row(room: room, in: txn)?.progress ?? .upToDate {
        case .upToDate: return .succeeded
        case .newerDesired: return .next(.prepare, payload.thawed())
        }
    }

    /// A stale notice is dropped only while its room's newest state is "typing": a late start would show a typer who is
    /// not there, while a late stop only clears what the server may still show, so it is kept.
    package func staleDisposal(_ payload: PublishTypingPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> StaleDisposal {
        guard case .interned(let room) = try txn.lookup(payload.room), let row = try TypingOutbox.row(room: room, in: txn),
            case .newerDesired = row.progress, case .typing = row.desired
        else {
            return .keep
        }
        return .drop
    }

    /// Every definitive rejection (not joined, forbidden) is a failure; the next state queues a new intent.
    package func interpret(_ rejection: ErrorCode, at step: PublishTypingStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the response proves the effect and the request is idempotent.
    package func verify(_ step: PublishTypingStep, _ payload: PublishTypingPayload, trace: TraceID) async -> VerificationOutcome<SentTyping> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: PublishTypingStep, _ payload: PublishTypingPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The newest state again, never the frozen one: a retry (after a rate limit's wait, a lost answer) goes back to
    /// `prepare`, so a start refused while the user stopped sends the stop, not a stale start that would show a typer
    /// who stopped, and the states that changed during the wait end in one request.
    package func resumption(of step: PublishTypingStep) -> Resumption<PublishTypingStep> {
        .rebaseFrom(.prepare)
    }

    /// A typing notice that failed for good is dropped: `bestEffort` work is never surfaced (backbone 4.6), so a
    /// failed row would wait for a Retry nobody sees.
    package func failing(_ payload: PublishTypingPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        .handledByOwner(discarding: [])
    }
}

/// The persisted state of one `sync.typing` intent: the room and, once `prepare` ran, the state and revision it froze.
///
/// JSON form `{"room": id, "frozen"?: {"typing": bool, "revision": n}}`.
package struct PublishTypingPayload: IntentPayload {
    /// The room.
    package let room: RoomId
    /// The frozen request, after `prepare`.
    package let request: TypingRequest

    /// A payload from its parts.
    package init(room: RoomId, request: TypingRequest) {
        self.room = room
        self.request = request
    }

    /// The payload with `frozen` as its request.
    func freezing(_ frozen: FrozenTyping) -> PublishTypingPayload {
        PublishTypingPayload(room: room, request: .frozen(frozen))
    }

    /// The payload with its request thawed, for another `prepare`.
    func thawed() -> PublishTypingPayload {
        PublishTypingPayload(room: room, request: .notFrozen)
    }

    /// The idempotency key: one live intent per room (DC 12.1 "coalesced per room").
    var key: IdempotencyKey {
        IdempotencyKey(kind: PublishTypingKind.id, naturalText: room.rawValue)
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        request = try json.decodeIfPresent(FrozenTyping.self, at: "frozen").map(TypingRequest.frozen) ?? .notFrozen
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch request {
        case .notFrozen: ["room": room.jsonValue()]
        case .frozen(let frozen): ["room": room.jsonValue(), "frozen": frozen.jsonValue()]
        }
    }
}

/// Whether a typing intent has frozen its request.
package enum TypingRequest: Sendable, Hashable {
    /// Not yet: `prepare` reads the newest desired state.
    case notFrozen
    /// The request `send` issues.
    case frozen(FrozenTyping)
}

/// The exact state a typing request sends, with the outbox revision it was read at.
package struct FrozenTyping: Sendable, Hashable, JSONCodable {
    /// The state.
    package let typing: OwnTyping
    /// The revision of `typing_outbox` it was read at.
    package let revision: OutboxRevision

    /// A frozen state from its parts.
    package init(typing: OwnTyping, revision: OutboxRevision) {
        self.typing = typing
        self.revision = revision
    }

    /// Decodes `{"typing": bool, "revision": n}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        typing = try json.decode(OwnTyping.self, at: "typing")
        revision = OutboxRevision(try json.decode(Int64.self, at: "revision"))
    }

    /// Encodes `{"typing": bool, "revision": n}`.
    package func jsonValue() -> JSONValue {
        ["typing": typing.jsonValue(), "revision": revision.value.jsonValue()]
    }
}

/// The steps of `sync.typing`.
package enum PublishTypingStep: String, IntentStep {
    /// Freeze the request for the current desired state (local).
    case prepare
    /// Send it (remote, value-idempotent).
    case send
}

/// What the server answered: the state is announced.
package struct SentTyping: Sendable, Equatable {
    /// An acknowledgement.
    package init() {}
}

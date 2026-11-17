package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// Keeps tracked device lists current (`e2ee.queryKeys`, EI 1.14, 1.34): one coalescing loop that queries the
/// users whose lists are `neverQueried` or `dirty`, up to 250 per request, until none is left.
///
/// Steps: `prepare` (local) picks the next batch with each user's dirty generation; `query` issues
/// `POST /keys/query` (`timeout: 10000`); recording applies the response (`DeviceQueryApplication`), tells the
/// kind's `DeviceListAnswers` which users it answered, and returns to `prepare`, which succeeds once nothing is
/// pending. A variant created after a stream restart starts with
/// `fetchChanges` (`GET /keys/changes`), which marks the listed users dirty, or every tracked user when the
/// server cannot answer for the old token (EI 1.14).
///
/// There is one live loop per store (`DeviceTracker` creates it under one idempotency key), so a burst of
/// dirty marks never queues more than one request at a time; users marked dirty while a request is in flight
/// keep the newer generation and are picked by the next `prepare`. Users whose server is in `failures` become
/// `failing` and are picked again once marked dirty: by a change the server reports, by a send that needs them, or by
/// the owner's retry timer on its growing pause (`FailingListRetries`), so a dead remote server costs a bounded number
/// of requests while the account idles (C75).
///
/// ```swift
/// try kinds.register(QueryKeysKind(device: own, sender: coordinator, changes: .serverChanges, answers: verification))
/// ```
package struct QueryKeysKind: IntentKind {
    /// `e2ee.queryKeys`.
    package static let id = IntentKindID("e2ee.queryKeys")
    /// Device lists must eventually be current.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = QueryKeysStep.prepare
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent only.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// Users per request (EI 1.14).
    package static let batchLimit: Int64 = 250

    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// How a stream restart's changed users are learned.
    private let changes: KeyChangeSource
    /// What learns which users an applied answer covered.
    private let answers: any DeviceListAnswers
    /// The account's homeserver clock, which stamps a list's validation when the query's answer carried no readable
    /// `Date` (the Mac's clock standing in while the server never told its time), and never later than its own reading:
    /// a list just answered is validated no earlier than the clock that judges its age (`DeviceListReadiness`) reads
    /// now. An answer whose `Date` lags that reading by more than the revalidation week (a server clock set back, or a
    /// clock that moved a week while the answer was on its way) would otherwise count as stale the moment it is
    /// stored, and every check would ask again at once, without end. None outside an owner.
    private let clock: (any HomeserverClock)?

    /// A full account's kind querying for `device` through `sender`, asking `/keys/changes` after a stream restart;
    /// nothing learns of its answers.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.init(device: device, sender: sender, changes: .serverChanges)
    }

    /// A kind querying for `device` through `sender`, learning a stream restart's changes from `changes`; nothing
    /// learns of its answers.
    package init(device: OwnDevice, sender: any RequestSender, changes: KeyChangeSource) {
        self.init(device: device, sender: sender, changes: changes, answers: UnheardListAnswers())
    }

    /// A kind querying for `device` through `sender`, learning a stream restart's changes from `changes`, that tells
    /// `answers` which users each applied answer covered, stamping a list from an undated answer on `clock`.
    package init(
        device: OwnDevice, sender: any RequestSender, changes: KeyChangeSource, answers: any DeviceListAnswers, clock: (any HomeserverClock)? = nil
    ) {
        self.device = device
        self.sender = sender
        self.changes = changes
        self.answers = answers
        self.clock = clock
    }

    /// `prepare` is local; the requests are reads.
    package func placement(of step: QueryKeysStep) -> StepPlacement {
        switch step {
        case .prepare: .local(.ordinary)
        case .fetchChanges, .query: .remote(.idempotent, .response)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: QueryKeysPayload) -> Lane {
        .independent
    }

    /// Picks the next batch, or ends the loop when nothing is pending.
    package func runLocal(_ step: QueryKeysStep, _ payload: QueryKeysPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<QueryKeysStep, QueryKeysPayload>
    {
        switch (step, payload.phase) {
        case (.prepare, .changesSince):
            return .next(.fetchChanges, payload)
        case (.prepare, .idle), (.prepare, .querying):
            let batch = try TrackedUserStore.pendingQueries(limit: Self.batchLimit, in: txn)
            return batch.isEmpty ? .succeeded : .next(.query, QueryKeysPayload(phase: .querying(batch)))
        case (.fetchChanges, _), (.query, _):
            return .failed(.localFault)
        }
    }

    /// Issues the step's request.
    package func runRemote(_ step: QueryKeysStep, _ payload: QueryKeysPayload, trace: TraceID) async throws(RemoteFailure)
        -> DeviceListResponse
    {
        let options = SendOptions(priority: .userInitiated, trace: trace)
        switch (step, payload.phase) {
        case (.fetchChanges, .changesSince(let from, let to)):
            guard case .serverChanges = changes else {
                return .changesUnavailable
            }
            do {
                let received = try await sender.send(GetKeysChanges(from: from, to: to), scope: device.scope, options: options)
                return .changes(changed: received.value.changed ?? [], left: received.value.left ?? [])
            } catch {
                switch error {
                case .rejected:
                    Log.crypto.notice("keys/changes refused for the old token; every tracked list becomes dirty")
                    return .changesUnavailable
                case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
                    .protocolViolation, .cancelled, .localFault:
                    throw RemoteFailure(e2ee: error)
                }
            }
        case (.query, .querying(let batch)):
            do {
                let received = try await sender.send(DeviceKeysQuery(users: batch.map(\.user)), scope: device.scope, options: options)
                let validation: ListValidation =
                    switch (UploadKeysKind.stamp(received.serverDate, clock: clock), clock?.now()) {
                    case (.known(let answered), .some(.known(let now))): .at(max(answered, now))
                    case (.known(let answered), _): .at(answered)
                    case (.confirmedAbsent, _), (.unknown, _), (.unavailable, _): .never
                    }
                return .devices(received.value, validation)
            } catch {
                throw RemoteFailure(e2ee: error)
            }
        case (.prepare, _), (.fetchChanges, _), (.query, _):
            throw .classified(.localFault)
        }
    }

    /// Applies the response and returns to `prepare`. `/keys/changes` marks the users it lists as changed dirty
    /// and untracks those it lists as left, except the own user, whose list is followed whatever rooms the account
    /// shares (EI 1.14), exactly as `device_lists.left` is handled. A `/keys/query` answer is applied to its batch,
    /// and `answers` then learns the batch's users in the same transaction, whatever the answer did for each (listed,
    /// failing, or still dirty for the next query).
    package func record(
        _ step: QueryKeysStep, _ response: DeviceListResponse, _ payload: QueryKeysPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<QueryKeysStep, QueryKeysPayload> {
        switch (response, payload.phase) {
        case (.changes(let changed, let left), _):
            for text in changed {
                guard let user = try? UserId(text), case .interned(let nid) = try txn.lookup(user) else { continue }
                _ = try TrackedUserStore.markDirty(user, nid: nid, in: &txn)
            }
            for text in left {
                guard let user = try? UserId(text), user != device.user, case .interned(let nid) = try txn.lookup(user) else { continue }
                try TrackedUserStore.untrack(user, nid: nid, in: &txn)
            }
        case (.changesUnavailable, _):
            try TrackedUserStore.markAllDirty(in: &txn)
        case (.devices(let result, let validation), .querying(let batch)):
            // The own list's answer may make this device's key requests answerable (`KeyReRequests`).
            let before = try KeyReRequests.askable(of: device, in: txn)
            _ = try DeviceQueryApplication.apply(result, to: batch, validation: validation, in: &txn)
            try KeyReRequests.followed(from: before, to: try KeyReRequests.askable(of: device, in: txn), in: &txn)
            try answers.deviceListsAnswered(batch.map(\.user), in: &txn)
        case (.devices, .idle), (.devices, .changesSince):
            return .failed(.localFault)
        }
        return .next(.prepare, QueryKeysPayload(phase: .idle))
    }

    /// A definitive rejection of a query fails the loop; the users stay pending and the next dirty mark starts
    /// a new loop (a failed intent never blocks its successor, backbone 4.2).
    package func interpret(_ rejection: ErrorCode, at step: QueryKeysStep) -> RejectionMeaning {
        Log.crypto.notice("device query rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// Never asked: reads are retried.
    package func verify(_ step: QueryKeysStep, _ payload: QueryKeysPayload, trace: TraceID) async
        -> VerificationOutcome<DeviceListResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: QueryKeysStep, _ payload: QueryKeysPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Reads are repeated as they are.
    package func resumption(of step: QueryKeysStep) -> Resumption<QueryKeysStep> {
        .resendCommittedBytes
    }
}

/// What a remote step of `e2ee.queryKeys` received.
package enum DeviceListResponse: Sendable {
    /// `/keys/changes`: the users whose lists changed and those who left.
    case changes(changed: [String], left: [String])
    /// `/keys/changes` refused the old token: every tracked list must be treated as changed.
    case changesUnavailable
    /// `/keys/query`: the per-item result and the homeserver's time of the answer.
    case devices(DeviceKeysQueryResult, ListValidation)
}

/// What learns, in the transaction that applies a `/keys/query` answer, which users the answer covered (EI 1.14): the
/// verification service, whose accepts and starts held for a peer device's keys go out then (EI 1.24).
package protocol DeviceListAnswers: Sendable {
    /// An answer covering `users` was applied: each is listed as the server answered, `failing`, or still dirty.
    func deviceListsAnswered(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure)
}

/// No component learns of the answers: a composition without verification flows.
package struct UnheardListAnswers: DeviceListAnswers {
    /// A composition without answers to tell.
    package init() {}

    /// Does nothing.
    package func deviceListsAnswered(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) {}
}

/// How the query loop learns which users changed across a stream restart (EI 1.14, 1.36).
package enum KeyChangeSource: Sendable, Equatable {
    /// `GET /keys/changes`, falling back to marking every tracked list dirty: a full account.
    case serverChanges
    /// Every tracked list is marked dirty without a request: a guest, whose list does not include `/keys/changes`.
    case markEveryListDirty
}

package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.answerRequests` (EI 1.22, 1.34): answers the open `m.room_key_request`s of this account's other devices.
///
/// The batch only records requests (and collapses a request with its cancellation, element-desktop#1571); this
/// coalescing job answers them in chunks. A requester this Mac trusts (`OwnTrustedDevices`: cross-signed under a
/// master key this Mac holds or verified) gets `m.forwarded_room_key` exported at our first index over Olm (after a key claim when no Olm session to
/// it exists); an unverified own device gets `m.room_key.withheld` with `m.unauthorised`; a session this device
/// does not hold is refused without an answer. Requests from devices not stored yet stay open until their list
/// arrives; other users' requests are never recorded at all. Every request waits while the own device list is being
/// read again (`tracked_user.list_state` other than 2, fresh), as secret requests do (`AnswerSecretRequestsJob`): a
/// batch that names the own user in `device_lists.changed` (another device reset the identity, or signed a device out)
/// may carry a request from a device that is no longer trusted, which the stale list would still trust (the audit's
/// S-2). Either owner drains it (`anyOwner`).
///
/// ```swift
/// try jobs.register(AnswerRequestsJob(device: own, creator: creator))
/// ```
package struct AnswerRequestsJob: DeferredJob {
    /// `e2ee.answerRequests`.
    package static let name = JobName("e2ee.answerRequests")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 4: another device's convenience, behind everything this device needs.
    package static let priority = JobPriority.normal
    /// Requests answered per chunk.
    static let requestsPerChunk = 20

    /// This device.
    private let device: OwnDevice
    /// Creates the to-device and claim intents.
    private let creator: IntentCreator

    /// A job answering for `device`, creating intents through `creator` (whose registry holds
    /// `SendToDeviceKind` and `ClaimKeysKind`).
    package init(device: OwnDevice, creator: IntentCreator) {
        self.device = device
        self.creator = creator
    }

    /// Whether a stored own device has an open request and the own list is fresh, or an answer
    /// ended without leaving.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Int> {
        if try IncomingRequestStore.hasUndelivered(in: snapshot) {
            return .chunk(Self.requestsPerChunk)
        }
        guard case .interned(let user) = try snapshot.lookup(device.user),
            !(try snapshot.query(OpenRequestsQuery.answerable, Parameters(user, Int64(1)))).isEmpty
        else {
            return .drained
        }
        return .chunk(Self.requestsPerChunk)
    }

    /// Nothing to do off the transaction.
    package func compute(_ plan: Int) async throws(JobFailure) -> Int {
        plan
    }

    /// Marks the answers whose intent ended without them leaving undelivered (room keys and secrets alike), then answers
    /// the next open requests: a forward over Olm leaves the request answering until it left (`IncomingRequestStore`).
    package func commit(_ output: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let swept = try IncomingRequestStore.sweepUndelivered(in: &txn)
        if swept > 0 {
            Log.crypto.notice("key or secret answers that never left: \(swept, privacy: .public)")
        }
        guard case .interned(let user) = try txn.lookup(device.user) else {
            return swept > 0 ? .progressed(processed: swept) : .drained
        }
        let open = try txn.query(OpenRequestsQuery.answerable, Parameters(user, Int64(output)))
        guard !open.isEmpty else {
            return swept > 0 ? .progressed(processed: swept) : .drained
        }
        var answered = 0
        for request in open {
            guard case .found(let requester) = try DeviceStore.device(request.requester, of: user, in: txn) else {
                continue
            }
            switch try answer(request, from: requester, in: &txn) {
            case .closed(let state):
                try txn.execute(RequestClose.close, Parameters(state, request.requester.rawValue, request.requestID), effect: .bookkeeping)
            case .sending(let batch):
                try IncomingRequestStore.answering(requester: request.requester, requestID: request.requestID, batch: batch, in: &txn)
            }
            answered += 1
        }
        Log.crypto.info("key requests answered: \(answered, privacy: .public)")
        return .progressed(processed: answered + swept)
    }

    /// Answers one request: the state it ends in, or the intent sending its forward.
    private func answer(_ request: OpenKeyRequest, from requester: StoredDevice, in txn: inout WriteTransaction)
        throws(StoreFailure) -> AnswerEnd
    {
        guard let session = try? FabricCore.MegolmSessionId(String(decoding: request.subject, as: UTF8.self)),
            let id = CryptoSessionID(session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: txn),
            case .interned(let room) = try txn.identifier(of: stored.room)
        else {
            return .closed(.refused)
        }
        let recipient = ToDeviceRecipient(user: device.user, device: requester)
        let outbox = ToDeviceOutbox(creator: creator)
        switch try OwnTrustedDevices.standing(of: requester, owner: device, in: txn) {
        case .untrusted:
            let notice: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": room.jsonValue(), "session_id": session.jsonValue(),
                "sender_key": .string(stored.sender.curve.base64), "code": "m.unauthorised",
            ]
            try outbox.sendPlaintext(
                type: try Self.eventType("m.room_key.withheld"),
                messages: [PlaintextToDevice(user: device.user, target: .device(requester.id), content: notice)], in: &txn)
            return .closed(.refused)
        case .trusted:
            let withheld: WithheldCode? =
                switch try WithheldNoticeStore.notice(for: session, sentBy: stored.sender.user, in: txn) {
                case .found(let code): code
                case .confirmedAbsent: nil
                }
            let content: JSONValue
            do {
                content = try ForwardedKeyContent.content(for: stored, session: session, room: room, withheld: withheld)
            } catch {
                Log.crypto.fault("held session does not export at its first index: \(cases: error)")
                return .closed(.refused)
            }
            let claims = try OlmChannels(creator: creator).claim(try OlmChannels.withoutSession([recipient], in: txn), in: &txn)
            let batches = try outbox.sendEncrypted(
                type: try Self.eventType("m.forwarded_room_key"), content: content, to: [recipient],
                dependencies: claims.map { IntentDependency(target: $0, kind: .mustSucceedFirst) }, in: &txn)
            guard let batch = batches.first else {
                return .closed(.refused)
            }
            return .sending(batch)
        }
    }

    /// The event type `name`.
    private static func eventType(_ name: String) throws(StoreFailure) -> EventType {
        do {
            return try EventType(name)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "\(name) is not an event type"))
        }
    }
}

/// How answering one request ended in its transaction.
enum AnswerEnd: Sendable {
    /// Closed in this state (refused with a notice or without an answer).
    case closed(IncomingState)
    /// An Olm answer is queued in this intent; the request is answering until it left.
    case sending(IntentID)
}

/// One open room-key request of a stored own device.
private struct OpenKeyRequest: SQLRowDecodable, Sendable {
    /// The requesting device.
    let requester: DeviceId
    /// The request ID.
    let requestID: String
    /// The session ID bytes.
    let subject: [UInt8]

    /// Decodes `requester, request_id, subject`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            requester = try DeviceId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        requestID = try row.text(1)
        subject = try row.blob(2)
    }
}

/// Open room-key requests whose requester is a stored device of this account, once the account's own device list is
/// fresh (`list_state` 2), as for secret requests: a request that arrives in the batch that marks the own list changed
/// (a reset of the identity on another device) waits for the list's `/keys/query`, so the requester is judged by the
/// current self-signing key, never by the one it may just have lost.
private enum OpenRequestsQuery: StoreQuery {
    /// Answerable now.
    case answerable

    /// The account's user and the limit.
    typealias Bindings = Parameters<UserNid, Int64>
    /// The request.
    typealias Row = OpenKeyRequest

    /// The SQL: open room-key requests of stored own devices, once the own list is fresh (`list_state` 2).
    var sql: StaticString {
        """
        SELECT r.requester, r.request_id, r.subject FROM incoming_request AS r
        WHERE r.state = 1 AND r.kind = 1
          AND EXISTS (SELECT 1 FROM device AS d WHERE d.user_nid = ?1 AND d.device_id = r.requester)
          AND EXISTS (SELECT 1 FROM tracked_user AS t WHERE t.user_nid = ?1 AND t.list_state = 2)
        ORDER BY r.requester, r.request_id LIMIT ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Closes one request with its final state.
private enum RequestClose: StoreStatement {
    /// The update.
    case close

    /// State, requester and request ID.
    typealias Bindings = Parameters<IncomingState, String, String>

    /// The SQL; a request cancelled meanwhile stays cancelled.
    var sql: StaticString {
        "UPDATE incoming_request SET state = ?1 WHERE requester = ?2 AND request_id = ?3 AND state = 1"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

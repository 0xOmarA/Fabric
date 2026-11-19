internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// Outgoing key requests (EI 1.22): opened for undecryptable events whose key may still come from another own
/// device, fulfilled when a copy arrives from any source, and cancelled on the wire once sent.
///
/// A UTD with reason `keyNotYetReceived`, `sentBeforeThisDevice` or `ratchetedPastIndex` gets one request per
/// session when no trusted backup can deliver it (the decryption service decides), this device is cross-signed and
/// another own cross-signed device exists to ask; otherwise no request is opened. An own device shares keys only with a
/// verified device, so an unverified one's requests could only go unanswered: its sessions are asked for when it is
/// verified (`KeyReRequests`), and until then its rows show their own reason, never that a key is being asked for. The `e2ee.requestKey` intent
/// waits 10 s for the key to arrive by itself, then asks only the own devices this Mac trusts
/// (`OwnTrustedDevices`, spec lines 1345 to 1350); requests are never sent to other users (matrix-js-sdk#2982). When
/// the key arrives after the request went out, a `request_cancellation` is owed to every own device, which
/// `KeyCancellations` sends at a bounded pace.
///
/// ```swift
/// try requests.ensure(session, room: room, roomNid: nid, in: &txn)   // from a UTD
/// try requests.fulfil(session, in: &txn)                             // a copy arrived
/// ```
struct KeyRequests: Sendable {
    /// This device.
    let device: OwnDevice
    /// Creates the request and cancellation intents.
    let creator: IntentCreator
    /// Whether this device asks at all.
    let policy: KeyRequestPolicy

    /// The `m.room_key_request` event type.
    static let requestType = "m.room_key_request"

    /// Whether `ensure` would open a request for `session` now, writing nothing: this device asks its own devices, no
    /// request of the session stands, and a trusted own device could answer (the bound on fetched history's asks,
    /// `HistoryKeyRequests`, queues only what would be asked).
    func wouldAsk(_ session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .ownDevices = policy else {
            return false
        }
        if case .found(let existing) = try KeyRequestStore.request(for: session, in: txn), try Self.stands(existing, in: txn) {
            return false
        }
        return try KeyReRequests.canAsk(device, in: txn)
    }

    /// Opens a request for `session` of `room` unless one still stands: a sent request, or a pending one whose
    /// intent is still live. A pending request whose intent ended without sending (a rejection, or retries
    /// exhausted while offline) is replaced, so a later undecryptable event of the session asks again. Returns whether
    /// it opened one.
    @discardableResult
    func ensure(_ session: MegolmSessionId, room: RoomId, roomNid: RoomNid, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard case .ownDevices = policy else {
            return false
        }
        if case .found(let existing) = try KeyRequestStore.request(for: session, in: txn), try Self.stands(existing, in: txn) {
            return false
        }
        // Only another own device this Mac trusts is ever asked. With none, a request could
        // only be cancelled unsent, and as a cancelled request does not stand, every further undecryptable event of the
        // session would open and cancel one again: on a first device with a long encrypted history, an intent and a
        // line per event and nothing sent. The intent still checks its targets when it freezes, for a device that
        // leaves in between. An unverified device is not asked for either: no own device answers it.
        guard try KeyReRequests.canAsk(device, in: txn) else {
            return false
        }
        let id = IntentID.random()
        let requestID = id.description
        let trace = TraceID.random()
        let insertion = try creator.insert(
            NewIntent<RequestKeyKind>(
                id: id, payload: RequestKeyPayload(session: session, room: room, requestID: requestID, stage: .planned),
                key: IdempotencyKey(kind: RequestKeyKind.id, naturalText: "\(session.rawValue)|\(requestID)"),
                source: .internalWork, dependencies: [], trace: trace),
            in: &txn)
        let intent: IntentID =
            switch insertion {
            case .inserted(let inserted), .alreadyPresent(let inserted), .alreadyLive(let inserted): inserted
            }
        try KeyRequestStore.open(session, room: roomNid, requestID: requestID, intent: intent, in: &txn)
        Log.crypto.debug("key request opened for session \(session.rawValue, privacy: .private(mask: .hash))")
        return true
    }

    /// Ends the outstanding request for `session`: a pending one simply ends (its intent observes it and sends
    /// nothing), a sent one is cancelled on the wire.
    func fulfil(_ session: MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .found(let request) = try KeyRequestStore.request(for: session, in: txn) else {
            return
        }
        switch request.state {
        case .pending:
            try KeyRequestStore.setState(.fulfilled, of: session, in: &txn)
        case .sent:
            try KeyRequestStore.setState(.cancelling, of: session, in: &txn)
            try KeyCancellations.schedule(in: &txn)
        case .fulfilled, .cancelled, .cancelling:
            break
        }
    }

    /// Whether `request` still stands, so no new request is opened for its session.
    static func stands(_ request: StoredKeyRequest, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        switch (request.state, request.intent) {
        case (.sent, _):
            return true
        case (.pending, .some(let intent)):
            guard case .found(let header) = try IntentRecords.header(of: intent, in: txn) else {
                return false
            }
            switch header.state {
            case .pending, .awaitingObservation, .parked: return true
            case .succeeded, .failed, .cancelled: return false
            }
        case (.pending, .none), (.fulfilled, _), (.cancelled, _), (.cancelling, _):
            return false
        }
    }

    /// The room of the outstanding request for `session`, if one is outstanding (forwards are accepted only
    /// then, EI 1.16).
    static func outstanding<Source: CryptoStateSource & ~Copyable>(_ session: MegolmSessionId, in source: borrowing Source)
        throws(StoreFailure) -> RoomNid?
    {
        guard case .found(let request) = try KeyRequestStore.request(for: session, in: source), request.state.isOutstanding else {
            return nil
        }
        return request.room
    }

    /// `m.room_key_request`.
    static func eventType() throws(StoreFailure) -> EventType {
        do {
            return try EventType(requestType)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.room_key_request is not an event type"))
        }
    }
}

/// Whether a device sends key requests (EI 1.22, 1.36).
package enum KeyRequestPolicy: Sendable, Equatable {
    /// To the account's own cross-signed devices: a full account.
    case ownDevices
    /// Never: a guest has no other device to ask, so `e2ee.requestKey` is registered but never created.
    case none
}

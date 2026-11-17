package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork

/// DC's in-room transport for EI's verification flows (EI 1.18, 1.24; DC 9.5, 12.1): every verification event is a
/// `sync.sendRoomEvent` intent on the room's verification lane, queued inside EI's transaction with an `outgoing` row
/// of kind `verification`, so it is encrypted with the verification purpose (both users' devices, never blocked by
/// the sharing policy), never waits behind a message parked on that policy, and is retried with its transaction
/// ID like any send.
///
/// A request goes to a direct chat with the user that this account has joined (`DirectRooms.existing`, DC 9.5's
/// lookup with `.joined`: a chat the user was only invited to would hold the send at its own-join prerequisite
/// forever); when there is none, `sync.openDM` creates one and queues the request once the room exists, and the
/// request's send waits for the own join, the encryption and the members like every send (DC 12.4), so it never
/// goes into a room not yet confirmed in room state (element-web#23819). The send's recording hands the
/// request's event ID to EI (`VerificationService.recordInRoomRequest`), which creates the flow; a send that
/// fails for good is handed to EI instead (`VerificationLaneFailures`), so it never blocks the lane.
///
/// ```swift
/// let flows = VerificationService(device: own, creator: creator, clock: clock, room: VerificationRoomSends(account: me, creator: creator))
/// ```
package struct VerificationRoomSends: VerificationRoomTransport {
    /// The `body` of a request, read by clients without in-room verification (the spec's fallback text).
    static let fallbackBody = "This device is requesting to verify your keys, but your client does not support in-room verification."

    /// The account's own user.
    private let account: UserId
    /// Creates the sends and direct-chat creations; its registry holds `SendRoomEventKind` and `OpenDMKind`.
    private let creator: IntentCreator
    /// Whether a direct chat is created for a request.
    private let chats: VerificationChats

    /// The transport of `account`, creating intents through `creator`.
    package init(account: UserId, creator: IntentCreator) {
        self.init(account: account, creator: creator, chats: .createdWhenNeeded)
    }

    /// Sends whose request with a user without a joined direct chat creates one, or not, as `chats` says (a guest may
    /// not create rooms, EI 1.36).
    package init(account: UserId, creator: IntentCreator, chats: VerificationChats) {
        self.account = account
        self.creator = creator
        self.chats = chats
    }

    /// Queues one event of a flow with `peer` on `room`'s verification lane.
    package func send(_ type: VerificationEventType, content: JSONValue, to peer: UserId, in room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    {
        guard case .object(let object) = content else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a verification event's content is not an object"))
        }
        try Self.queue(try Self.eventType(type.wireValue), content: object, send: .flowEvent(peer: peer), room: room, creator: creator, in: &txn)
        return .queued
    }

    /// Queues `request` to `user` in their direct chat, or creates the chat to send it once the room exists.
    package func request(_ request: InRoomVerificationRequest, to user: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    {
        guard case .object(let content) = RoomMessageContent(body: Self.fallbackBody, kind: .keyVerificationRequest(request)).jsonValue() else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a verification request's content is not an object"))
        }
        switch try DirectRooms.existing(with: user, account: account, presence: .joined, in: txn) {
        case .existing(let room):
            try Self.queue(try Self.requestType, content: content, send: .request(to: user), room: room, creator: creator, in: &txn)
        case .none where chats == .neverCreated:
            return .noDirectChat
        case .none:
            let payload = RoomCreationPayload(request: OpenDMKind.request(with: user), purpose: .verificationRequest(to: user, content: content))
            let id = IntentID.random()
            _ = try creator.insert(
                NewIntent<OpenDMKind>(
                    id: id, payload: payload, key: IdempotencyKey(kind: OpenDMKind.id, natural: id.bytes), source: .internalWork, dependencies: [],
                    trace: TraceID.random()),
                in: &txn)
        }
        return .queued
    }

    /// Queues `request` to `user` in `room` while it is still the account's joined direct chat with `user`, the one the
    /// person saw; otherwise nothing, and no chat is created (`unavailable`).
    package func request(_ request: InRoomVerificationRequest, to user: UserId, inChat room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    {
        guard case .existing(let found) = try DirectRooms.existing(with: user, account: account, presence: .joined, in: txn), found == room else {
            return .unavailable
        }
        guard case .object(let content) = RoomMessageContent(body: Self.fallbackBody, kind: .keyVerificationRequest(request)).jsonValue() else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a verification request's content is not an object"))
        }
        try Self.queue(try Self.requestType, content: content, send: .request(to: user), room: room, creator: creator, in: &txn)
        return .queued
    }

    /// Whether a request of this device to `user` in `room` is queued or in flight: an `outgoing` row of kind
    /// `verification` whose content is a request to `user` and whose send has not returned an event ID (a returned one
    /// is recorded in the same transaction, `SendRecording`) or failed for good. The room's rows are few: its queue.
    package func ownRequest(to user: UserId, in room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OwnRequestSend {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return .absent
        }
        for row in try txn.query(OutgoingRoomQuery.ofRoom, nid) {
            let record = try row.record(in: txn)
            guard record.kind == .verification else {
                continue
            }
            switch record.phase {
            case .sent, .failed, .withdrawn:
                continue
            case .queued, .waiting, .uploading, .sending, .blocked:
                break
            }
            let content = try OutgoingRows.content(of: record, in: txn)
            if content["msgtype"] == .string(Self.requestMessageType), content["to"] == .string(user.rawValue) {
                return .unrecorded
            }
        }
        return .absent
    }

    /// The `msgtype` of an in-room request.
    static let requestMessageType = "m.key.verification.request"

    /// Queues `content` of `type` on `room`'s verification lane: one send intent and its `outgoing` row at the
    /// intent's lane position, as a command import does (DC 12.3).
    static func queue(_ type: EventType, content: JSONObject, send: VerificationSend, room: RoomId, creator: IntentCreator, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let transaction = TransactionId.generate()
        let payload = SendRoomEventPayload(
            room: room, lane: .verification(send), transaction: transaction, eventType: type, target: .none, media: .none, stage: .fresh)
        let id = IntentID.random()
        let new = NewIntent<SendRoomEventKind>(
            id: id, payload: payload, key: IdempotencyKey(kind: SendRoomEventKind.id, natural: id.bytes), source: .internalWork, dependencies: [],
            trace: TraceID.random())
        guard case .inserted(let inserted) = try creator.insert(new, in: &txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a fresh verification send's intent ID already exists"))
        }
        try OutgoingRows.insert(
            NewOutgoing(
                transaction: transaction, intent: inserted, room: room, laneSequence: try LanePosition.of(inserted, in: txn), kind: .verification,
                target: .none, thread: .main, content: content),
            in: &txn)
    }

    /// `m.room.message`, the type of an in-room request.
    static var requestType: EventType {
        get throws(StoreFailure) { try eventType("m.room.message") }
    }

    /// The event type `text`, which Fabric's own constants always satisfy.
    private static func eventType(_ text: String) throws(StoreFailure) -> EventType {
        do {
            return try EventType(text)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a verification event type is not an event type"))
        }
    }
}

/// Whether a verification request with a user creates a direct chat when none is joined (EI 1.24, 1.36).
package enum VerificationChats: Sendable, Equatable {
    /// One is created (`sync.openDM`): a full account.
    case createdWhenNeeded
    /// None is: a guest, whose request then goes to the user's devices by to-device messages.
    case neverCreated
}

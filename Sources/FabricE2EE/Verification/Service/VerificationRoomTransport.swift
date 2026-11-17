package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// How in-room verification events leave this device (EI 1.24): verification with another user runs in the DM,
/// created through DC and confirmed in room state before the request is sent (element-web#23819), and in-room
/// verification messages use the dedicated session of EI 1.18. DC's send pipeline implements it
/// (`VerificationRoomSends`: it owns room sends, DMs and the room's verification lane); FabricE2EE only declares
/// it, at the lowest consuming level (backbone G2).
///
/// The request's event ID is the flow ID, known only once the event is sent; DC reports it through
/// `VerificationService.recordInRoomRequest`, which creates the flow (or adopts the events that arrived for it
/// first). The flow's other events name their peer, so DC encrypts them for both users' devices only
/// (`SendPurpose.verification`).
///
/// ```swift
/// let service = VerificationService(
///     device: own, creator: creator, clock: clock, room: VerificationRoomSends(account: me, creator: creator), release: release)
/// ```
package protocol VerificationRoomTransport: Sendable {
    /// Queues one verification event of a flow with `peer` in `room`, inside the caller's transaction.
    func send(_ type: VerificationEventType, content: JSONValue, to peer: UserId, in room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    /// Queues a verification request to `user` in their DM (creating it first when there is none).
    func request(_ request: InRoomVerificationRequest, to user: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    /// Queues a verification request to `user` in the direct chat `room` only: `unavailable` when it is no longer the
    /// account's joined direct chat with `user`. Never creates a chat.
    func request(_ request: InRoomVerificationRequest, to user: UserId, inChat room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    /// Whether this device's request to `user` in `room` is queued or in flight with its event ID not recorded yet: the
    /// only case in which an in-room event for an unknown flow may belong to this device (EI 1.24, the fan-out race).
    func ownRequest(to user: UserId, in room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OwnRequestSend
}

/// Whether this device has an in-room request on its way whose event ID it does not know yet.
package enum OwnRequestSend: Sendable, Equatable {
    /// A request to that user in that room is queued or in flight; its event ID is not recorded.
    case unrecorded
    /// None: every request this device sent there is recorded, failed, or was never queued.
    case absent
}

/// Whether the transport queued an event.
package enum RoomTransportOutcome: Sendable, Equatable {
    /// Queued; it is sent on the room's verification lane by DC's send pipeline.
    case queued
    /// In-room verification is not available in this composition.
    case unavailable
    /// The account has no joined direct chat with the user and may not create one (a guest, EI 1.36): the service
    /// sends a to-device request to the user's devices instead.
    case noDirectChat
}

/// The transport of a composition without DC's send pipeline (EI's own unit and integration compositions; every
/// account runtime uses DC's `VerificationRoomSends`): nothing is queued, and a verification with another user is
/// refused typed (`StartRefusal.inRoomUnavailable`) instead of waiting forever.
package struct UnavailableRoomTransport: VerificationRoomTransport {
    /// The transport.
    package init() {}

    /// Queues nothing.
    package func send(_ type: VerificationEventType, content: JSONValue, to peer: UserId, in room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    {
        .unavailable
    }

    /// Queues nothing.
    package func request(_ request: InRoomVerificationRequest, to user: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    {
        .unavailable
    }

    /// Queues nothing.
    package func request(_ request: InRoomVerificationRequest, to user: UserId, inChat room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    {
        .unavailable
    }

    /// Nothing is ever queued, so no request is on its way.
    package func ownRequest(to user: UserId, in room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OwnRequestSend {
        .absent
    }
}

/// One in-room verification event as DC hands it over from a batch (`InRoomVerificationIngest`): an
/// `m.room.message` request or an `m.key.verification.*` event, decrypted when the room is encrypted, with the
/// cleartext `m.relates_to` of the encrypted envelope put back into its content.
package struct RoomVerificationEvent: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The event ID.
    package let eventId: EventId
    /// The sender.
    package let sender: UserId
    /// The event type (`m.room.message` or `m.key.verification.*`).
    package let type: String
    /// The content.
    package let content: JSONValue
    /// `origin_server_ts`, which the spec's request age check uses for in-room requests.
    package let originServerTimestamp: Int64

    /// An event from its parts.
    package init(room: RoomId, eventId: EventId, sender: UserId, type: String, content: JSONValue, originServerTimestamp: Int64) {
        self.room = room
        self.eventId = eventId
        self.sender = sender
        self.type = type
        self.content = content
        self.originServerTimestamp = originServerTimestamp
    }
}

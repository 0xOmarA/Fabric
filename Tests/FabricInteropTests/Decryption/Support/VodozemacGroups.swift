import FabricCore
import FabricCrypto
import FabricJSON
import FabricProtocol

/// vodozemac 0.10 Megolm group sessions in the oracle (`GroupSession`, `InboundGroupSession`): the sending side
/// of every room event and every session key these tests hand to Fabric, so the bytes Fabric decrypts and
/// imports are an independent implementation's.
struct VodozemacGroup: Sendable {
    /// The oracle.
    let oracle: Vodozemac
    /// The group's handle.
    let handle: Int64
    /// The session ID.
    let sessionId: FabricCore.MegolmSessionId
    /// The signed session key (version 2) at index 0, as `m.room_key` carries it.
    let sessionKey: String

    /// `count` new group sessions, created in one round trip.
    static func create(_ oracle: Vodozemac, count: Int) async throws -> [VodozemacGroup] {
        try await oracle.many("group_new", Array(repeating: .object(JSONObject()), count: count)).map { result in
            VodozemacGroup(
                oracle: oracle, handle: try result.member("group").int64(),
                sessionId: try FabricCore.MegolmSessionId(try result.member("session_id").string()),
                sessionKey: try result.member("session_key").string())
        }
    }

    /// The `m.room_key` content sharing this session for `room`.
    func roomKey(room: RoomId) -> JSONValue {
        [
            "algorithm": "m.megolm.v1.aes-sha2", "room_id": room.jsonValue(), "session_id": sessionId.jsonValue(),
            "session_key": .string(sessionKey),
        ]
    }

    /// The unsigned export of this session at `index` (forwards, backups), as vodozemac's `export_at` writes it.
    func exported(at index: Int) async throws -> String {
        let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(sessionKey)])
        let export = try await oracle.send(
            "inbound_group_export", ["inbound": .number(JSONNumber(try inbound.member("inbound").int64())), "index": .number(JSONNumber(index))])
        return try export.member("exported").string()
    }

    /// Fabric's inbound copy of the export at `index`.
    func inboundCopy(at index: Int) async throws -> MegolmInboundState {
        try Megolm.inbound(importing: try MegolmExportedKey(base64: try await exported(at: index)))
    }
}

/// One room event as a Megolm sender built it.
struct MegolmRoomEvent: Sendable {
    /// The event ID.
    let id: EventId
    /// The sender.
    let sender: UserId
    /// The plaintext payload that was encrypted.
    let payload: JSONValue
    /// The `m.room.encrypted` content.
    let content: EncryptedEventContent
}

/// Encrypts room events with vodozemac groups.
enum MegolmEvents {
    /// One encryption request.
    struct Plan: Sendable {
        /// The group that encrypts.
        let group: VodozemacGroup
        /// The event ID.
        let id: EventId
        /// The sender.
        let sender: UserId
        /// The plaintext payload.
        let payload: JSONValue
        /// The cleartext `m.relates_to` copy, when the event relates.
        let relatesTo: RelatesToContent?

        /// A plan from its parts.
        init(group: VodozemacGroup, id: EventId, sender: UserId, payload: JSONValue, relatesTo: RelatesToContent? = nil) {
            self.group = group
            self.id = id
            self.sender = sender
            self.payload = payload
            self.relatesTo = relatesTo
        }
    }

    /// Encrypts every plan, in order, in one round trip: each group's index advances once per plan of it.
    static func encrypt(_ plans: [Plan], with oracle: Vodozemac) async throws -> [MegolmRoomEvent] {
        let items: [JSONValue] = plans.map {
            ["group": .number(JSONNumber($0.group.handle)), "plaintext": .string(Base64.encode($0.payload.encoded()))]
        }
        let results = try await oracle.many("group_encrypt", items)
        return try zip(plans, results).map { plan, result in
            MegolmRoomEvent(
                id: plan.id, sender: plan.sender, payload: plan.payload,
                content: EncryptedEventContent(
                    payload: .megolm(MegolmCiphertext(ciphertext: try result.member("body").string(), sessionId: plan.group.sessionId)),
                    relatesTo: plan.relatesTo))
        }
    }

    /// A text message payload of `room`.
    static func text(_ body: String, room: RoomId) -> JSONValue {
        ["type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(body)], "room_id": room.jsonValue()]
    }
}

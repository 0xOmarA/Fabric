internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol

/// Builds the content of an `m.forwarded_room_key` answering an own device's request (EI 1.22).
///
/// The one file of `KeySharing/` that reads key bytes (reveal allowlist, lint L5): the session is exported at
/// the held copy's first index and its Base64 text goes into the content, which travels only inside an Olm
/// message to the requesting device (its intent payload is sealed at rest, DC 2.4).
///
/// ```swift
/// let content = try ForwardedKeyContent.content(for: stored, session: id, room: room, withheld: notice)
/// ```
enum ForwardedKeyContent {
    /// The forward of the held copy `stored` of `session` in `room`; `withheld` is the code of a withheld notice
    /// held for the session, carried along as the spec allows.
    static func content(
        for stored: StoredInboundSession, session: FabricCore.MegolmSessionId, room: RoomId, withheld: WithheldCode?
    ) throws(MegolmError) -> JSONValue {
        let exported = try Megolm.export(stored.state, at: stored.state.firstKnownIndex)
        let key = exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
        var content = JSONObject(members: [
            JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2"),
            JSONObject.Member(key: "room_id", value: room.jsonValue()),
            JSONObject.Member(key: "sender_key", value: .string(stored.sender.curve.base64)),
            JSONObject.Member(key: "session_id", value: session.jsonValue()),
            JSONObject.Member(key: "session_key", value: .string(key)),
            JSONObject.Member(key: "sender_claimed_ed25519_key", value: .string(stored.sender.claimedEd25519.base64)),
            JSONObject.Member(key: "forwarding_curve25519_key_chain", value: .array([])),
        ])
        if case .shared = stored.sharedHistory {
            content["shared_history"] = true
        }
        if let withheld {
            content["withheld"] = ["code": .string(withheld.wireValue)]
        }
        return .object(content)
    }
}

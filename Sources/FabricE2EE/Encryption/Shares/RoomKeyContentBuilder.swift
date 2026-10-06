internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Builds the `m.room_key` content that shares an outbound session from a device's first index (EI 1.18,
/// 1.19).
///
/// The one file of `Encryption/` that reads key bytes (reveal allowlist, lint L5): the signed session key's
/// Base64 text goes into the content, which travels only inside an Olm message to the recipient device and is
/// sealed at rest inside the `e2ee.sendToDevice` payload (DC 2.4). A device entitled from the session's current
/// index gets the key at that index; a device entitled from an earlier index (a late share, a deferred
/// recipient, a repaired channel) gets the key at its own index, derived from the stored index-0 key, so no
/// device learns keys for messages before its entitlement.
///
/// ```swift
/// let content = try RoomKeyContentBuilder.content(for: stored, room: room, from: 3)
/// ```
enum RoomKeyContentBuilder {
    /// The `m.room_key` content of `session` for `room`, starting at message index `index`.
    static func content(for session: StoredOutboundSession, room: RoomId, from index: UInt32) throws(StoreFailure) -> JSONValue {
        let key: MegolmSessionKey
        do {
            key = try Megolm.sessionKey(try ratchetState(of: session, at: MessageIndex(index)))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.outbound session key could not be signed"))
        }
        let text = key.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
        var content = JSONObject(members: [
            JSONObject.Member(key: "algorithm", value: .string(EncryptionAlgorithm.megolmV1.wireValue)),
            JSONObject.Member(key: "room_id", value: room.jsonValue()),
            JSONObject.Member(key: "session_id", value: .string(session.sessionId.value)),
            JSONObject.Member(key: "session_key", value: .string(text)),
        ])
        content["shared_history"] = .bool(session.sharedHistory == .shared)
        return .object(content)
    }

    /// The outbound state whose ratchet sits at `index`: the current state when the index is the next one,
    /// otherwise the stored index-0 ratchet advanced to it, with the session's signing key.
    private static func ratchetState(of session: StoredOutboundSession, at index: MessageIndex) throws(MegolmError)
        -> MegolmOutboundState
    {
        guard index != session.state.nextIndex else {
            return session.state
        }
        guard index < session.state.nextIndex else {
            throw .unknownMessageIndex(firstKnown: session.state.nextIndex)
        }
        let initial = try Megolm.inbound(from: session.initialKey)
        return MegolmOutboundState(ratchet: initial.ratchet.advanced(to: index), signingKey: session.state.signingKey)
    }
}

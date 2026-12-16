internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Builds the `RoomKeyBundle` of one room and encrypts it as an attachment (EI 1.29, 1.30 steps 3 and 4).
///
/// Only shareable sessions (`shared_history`, EI 1.21) go into `room_keys`, each exported at the held copy's
/// first index; every other session of the room is listed in `withheld` with `m.history_not_shared`, as the
/// spec asks. The JSON is encrypted with a fresh attachment key (AES-CTR, SHA-256 over the ciphertext).
///
/// ```swift
/// guard let built = try BundleBuilder.build(room: room, nid: nid, in: txn) else { return .succeeded }
/// ```
enum BundleBuilder {
    /// The encrypted bundle of `room`, or `nil` when the store holds no session of it.
    static func build(room: RoomId, nid: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> BuiltBundle? {
        var shared: [BundledSession] = []
        var withheld: [RoomKeyWithheldContent] = []
        for text in try txn.query(RoomSessionsQuery.byRoom, nid) {
            guard let session = try? MegolmSessionId(text), let id = CryptoSessionID(session),
                case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: txn)
            else {
                continue
            }
            switch stored.sharedHistory {
            case .shared:
                guard let key = try? SessionKeyCoding.historicKey(of: stored, room: room) else {
                    continue
                }
                shared.append(key)
            case .notShared:
                withheld.append(
                    RoomKeyWithheldContent(
                        algorithm: .megolmV1, roomId: room, sessionId: session, senderKey: stored.sender.curve.base64, code: .historyNotShared,
                        reason: "History not shared"))
            }
        }
        guard !shared.isEmpty || !withheld.isEmpty else {
            return nil
        }
        let plaintext = RoomKeyBundle(roomKeys: shared, withheld: withheld).jsonValue().encoded()
        do {
            var encryptor = try AttachmentEncryptor()
            let ciphertext = try encryptor.encrypt(plaintext)
            return BuiltBundle(ciphertext: ciphertext, encryption: encryptor.finish(), roomKeys: shared.count, withheld: withheld.count)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.historyBundle attachment cipher failed"))
        }
    }
}

/// The session IDs of one room.
private enum RoomSessionsQuery {
    /// Binds the room.
    /// The index `inbound_megolm_by_room` serves it.
    static let byRoom: some StoreQuery<RoomNid, String> = E2EEModule.query(
        "SELECT session_id FROM inbound_megolm WHERE room_nid = ? ORDER BY session_nid"
    )
}

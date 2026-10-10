import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import Foundation

/// Decrypts a room's Megolm events with the inbound sessions Fabric stored, the way the decryption service
/// will (W5.1): here only to show that a room key Fabric received over Olm opens the sender's messages.
enum RoomDecryption {
    /// The bodies of the `m.room.encrypted` events of `room` in a `/sync` body that Fabric's stored sessions
    /// decrypt, in timeline order. Items that are not events (no `event_id` or `type`, as a hostile server splices
    /// in) are skipped and a repeated event counts once, as Fabric's ingest treats them.
    static func bodies(of room: RoomId, in syncBody: [UInt8], store: E2EEStore) async throws -> [String] {
        let joined = try JSONDocument.parse(syncBody).root.member("rooms").member("join")
        let items = try joined[JSONKey(room.rawValue)]?.member("timeline").member("events").elements() ?? []
        var seen: Set<String> = []
        let events = items.filter { item in
            guard let id = try? item.decode(String.self, at: "event_id"), (try? item.decode(String.self, at: "type")) != nil else {
                return false
            }
            return seen.insert(id).inserted
        }
        let encrypted = try events.filter { try $0.decode(String.self, at: "type") == "m.room.encrypted" }.map { event in
            EncryptedRoomEvent(
                session: try event.member("content").decode(String.self, at: "session_id"),
                ciphertext: try event.member("content").decode(String.self, at: "ciphertext"))
        }
        var bodies: [String] = []
        for event in encrypted {
            let session = FabricCrypto.MegolmSessionId(signingKey: try Ed25519PublicKey(base64: event.session))
            let lookup = try await store.read { txn throws(StoreFailure) in try InboundMegolmStore.session(session, in: txn) }
            guard case .found(let stored) = lookup else {
                continue
            }
            let decryption = try Megolm.decryptNow(stored.state, try MegolmMessage(base64: event.ciphertext), cache: MegolmRatchetCache())
            let plaintext = decryption.plaintext.withSecretBytes { $0 }
            bodies.append(try JSONDocument.parse(plaintext).root.member("content").decode(String.self, at: "body"))
        }
        return bodies
    }
}

/// One encrypted room event's Megolm part.
private struct EncryptedRoomEvent {
    /// `session_id`.
    let session: String
    /// `ciphertext`.
    let ciphertext: String
}

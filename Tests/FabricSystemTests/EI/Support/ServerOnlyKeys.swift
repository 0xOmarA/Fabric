import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Room keys that exist only in the server's backup (C73): another device of the user (a second session that never
/// runs Fabric code) uploads Megolm sessions that vodozemac made (`Tests/Peers/EI/vodo_oracle.py`, EI 4.1 level L2),
/// each exported at index 0 and encrypted for the current version's public key with vodozemac's `PkEncryption`. No
/// Fabric device ever received these sessions, so a `resetBackup` can keep them only by restoring them first.
enum ServerOnlyKeys {
    /// Uploads `count` new sessions of `room` into `user`'s current backup version as `uploader`; returns their
    /// session IDs.
    static func upload(_ count: Int, in room: RoomId, of user: TestAccount, as uploader: TestAccount, scenario: SystemScenario) async throws
        -> Set<String>
    {
        guard let version = try await BackupVersions.current(of: user, in: scenario) else {
            throw HarnessFailure.malformed(what: "the backup", reason: "no version to upload server-only keys into")
        }
        let publicKey = try await BackupVersions.publicKey(of: user, in: scenario)
        let sessions = try await oracle { peer in
            var sessions: [JSONObject.Member] = []
            for _ in 0..<count {
                sessions.append(try await session(from: peer, for: publicKey))
            }
            return sessions
        }
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/room_keys/keys", query: ["version": version],
                body: ["rooms": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(room.rawValue), value: ["sessions": .object(JSONObject(members: sessions))])]))]),
            as: uploader
        ).requiring(status: 200..<300, path: "room_keys/keys")
        return Set(sessions.map(\.key.rawValue))
    }

    /// One new vodozemac session as a backup entry (`KeyBackupData`) keyed by its session ID.
    private static func session(from peer: JSONLinePeer, for publicKey: String) async throws -> JSONObject.Member {
        let group = try await peer.send("group_new", [:])
        let inbound = try await peer.send("inbound_group_new", ["session_key": .string(try group.decode(String.self, at: "session_key"))])
        let exported = try await peer.send("inbound_group_export", ["inbound": .number(JSONNumber(try inbound.decode(Int64.self, at: "inbound"))), "index": 0])
        let sender = try await peer.send("account_new", [:])
        let plaintext: JSONValue = [
            "algorithm": "m.megolm.v1.aes-sha2", "sender_key": .string(try sender.decode(String.self, at: "identity_key")),
            "session_key": .string(try exported.decode(String.self, at: "exported")),
            "sender_claimed_keys": ["ed25519": .string(try sender.decode(String.self, at: "ed25519_key"))], "forwarding_curve25519_key_chain": [],
        ]
        let sealed = try await peer.send(
            "pk_encrypt", ["public_key": .string(publicKey), "plaintext": .string(Data(plaintext.encoded()).base64EncodedString())])
        let data: JSONValue = [
            "first_message_index": 0, "forwarded_count": 0, "is_verified": false,
            "session_data": [
                "ephemeral": .string(try sealed.decode(String.self, at: "ephemeral")), "ciphertext": .string(try sealed.decode(String.self, at: "ciphertext")),
                "mac": .string(try sealed.decode(String.self, at: "mac")),
            ],
        ]
        return JSONObject.Member(key: JSONKey(try group.decode(String.self, at: "session_id")), value: data)
    }

    /// Runs `body` with a started oracle and stops it afterwards, also when `body` throws.
    private static func oracle<Result: Sendable>(_ body: (JSONLinePeer) async throws -> Result) async throws -> Result {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "vodo-oracle")
        let script = environment.peersDirectory.appending(path: "EI/vodo_oracle.py", directoryHint: .notDirectory)
        let peer = JSONLinePeer(
            process: try ManagedProcess.launch(
                ProcessSpec(
                    name: "vodo-oracle", executable: environment.python, arguments: [script.path(percentEncoded: false)],
                    environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                    logFile: directory.appending(path: "vodo-oracle.log", directoryHint: .notDirectory), input: .commands, output: .lines)))
        do {
            let result = try await body(peer)
            await peer.stop()
            return result
        } catch {
            await peer.stop()
            throw error
        }
    }
}

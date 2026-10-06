import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestHarness
import Foundation

/// The vodozemac oracle of `Tests/Peers/EI/vodo_oracle.py` (EI 4.1 level L2) as another client: it creates
/// Megolm sessions, exports them and encrypts backup `session_data` with `PkEncryption`, so the sessions a test
/// puts on the server were made by an implementation Fabric did not write.
struct VodozemacPeer: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// Runs `body` with a started oracle and stops it afterwards, also when `body` throws.
    static func with<Result: Sendable>(_ body: (VodozemacPeer) async throws -> Result) async throws -> Result {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "vodo_oracle")
        let path = environment.peersDirectory.appending(path: "EI/vodo_oracle.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "vodo_oracle", executable: environment.python, arguments: [path.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "vodo_oracle.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let oracle = VodozemacPeer(peer: JSONLinePeer(process: process))
        do {
            let result = try await body(oracle)
            await oracle.peer.stop()
            return result
        } catch {
            await oracle.peer.stop()
            throw error
        }
    }

    /// A new vodozemac Megolm session exported at index 0: its ID and the export's Base64.
    func exportedSession() async throws -> ExportedVodozemacSession {
        let group = try await peer.send("group_new", [:])
        let inbound = try await peer.send("inbound_group_new", ["session_key": .string(try group.decode(String.self, at: "session_key"))])
        let exported = try await peer.send(
            "inbound_group_export", ["inbound": .number(JSONNumber(try inbound.decode(Int64.self, at: "inbound"))), "index": 0])
        return ExportedVodozemacSession(
            sessionId: try group.decode(String.self, at: "session_id"), exported: try exported.decode(String.self, at: "exported"))
    }

    /// `plaintext` encrypted with vodozemac's `PkEncryption` for `publicKey`, as `session_data`.
    func encrypt(_ plaintext: [UInt8], for publicKey: Curve25519PublicKey) async throws -> JSONValue {
        let message = try await peer.send("pk_encrypt", ["public_key": .string(publicKey.base64), "plaintext": .string(Base64.encode(plaintext))])
        return [
            "ciphertext": .string(try message.decode(String.self, at: "ciphertext")), "mac": .string(try message.decode(String.self, at: "mac")),
            "ephemeral": .string(try message.decode(String.self, at: "ephemeral")),
        ]
    }
}

/// A vodozemac session exported at index 0.
struct ExportedVodozemacSession: Sendable, Equatable {
    /// The session ID.
    let sessionId: String
    /// The export, Base64.
    let exported: String
}

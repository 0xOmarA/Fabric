import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Import Keys keeps every key of the file (the owner will import his file again once this lands): a session whose
/// creating device this Mac does not list is held, sealed, until the first message of its session names its sender;
/// importing the same file again, or an older copy, adds and replaces nothing; and every session the import does not
/// take is counted with its reason. The import runs as the drain runs it, one chunk at a time (`ImportKeysJob`), on a
/// file written by Fabric's own export writer.
@Suite(.serialized, .scratchDirectory)
struct HeldImportCopyTests {
    /// Bob's session, from a device this Mac never listed, is imported before any message of it exists: the import says
    /// it is held. Bob's message then arrives and decrypts with it; a message of the same session sent as mallory is
    /// refused, the session's owner bound to its first message's sender. Without the hold the import counted the session
    /// as without a known sender and dropped it, and bob's message stayed unreadable.
    @Test func aKeyImportedBeforeItsMessageIsHeldAndDecryptsThatMessage() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        var session = try Megolm.newOutbound()
        let file = try ImportFile.write([try ImportFile.element(of: session, createdBy: bob, in: unit.room)])

        // Act
        let outcome = try await ImportFile.run(file, on: unit)
        let first = try await unit.events(["$from-bob"], from: bob.user, session: &session)
        _ = try await unit.decrypt(first)
        let forged = try await unit.events(["$as-mallory"], from: try UserId("@mallory:fabric.test"), session: &session)
        _ = try await unit.decrypt(forged)

        // Assert
        var expected = KeyImportCounts()
        expected.held = 1
        #expect(outcome == .imported(expected))
        guard case .decrypted = try await unit.read(first[0]) else {
            Issue.record("bob's message stayed undecryptable: \(String(describing: try await unit.reason(of: first[0])))")
            return
        }
        #expect(try await unit.reason(of: forged[0]) == .invalid(.senderMismatch))
    }

    /// A file with one session whose message is already waiting (imported) and one whose message is not (held) is
    /// imported twice: the second import takes nothing, both sessions are already on this Mac. A file holding the held
    /// session only from its second message on is then imported: it is already on this Mac too, and the held copy that
    /// starts at the first message stays, so that first message, arriving last, decrypts.
    @Test func importingTheSameFileTwiceOrAnOlderCopyAddsAndReplacesNothing() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        var waited = try Megolm.newOutbound()
        var later = try Megolm.newOutbound()
        let file = try ImportFile.write([
            try ImportFile.element(of: waited, createdBy: bob, in: unit.room), try ImportFile.element(of: later, createdBy: bob, in: unit.room),
        ])
        let older = try ImportFile.write([try ImportFile.element(of: later, createdBy: bob, in: unit.room, from: 1)])
        let waiting = try await unit.events(["$waiting"], from: bob.user, session: &waited)
        _ = try await unit.decrypt(waiting)

        // Act
        let firstImport = try await ImportFile.run(file, on: unit)
        let secondImport = try await ImportFile.run(file, on: unit)
        let olderImport = try await ImportFile.run(older, on: unit)
        let message = try await unit.events(["$later"], from: bob.user, session: &later)
        _ = try await unit.decrypt(message)

        // Assert
        var first = KeyImportCounts()
        first.imported = 1
        first.held = 1
        var again = KeyImportCounts()
        again.alreadyHere = 2
        var olderCounts = KeyImportCounts()
        olderCounts.alreadyHere = 1
        #expect(firstImport == .imported(first))
        #expect(secondImport == .imported(again))
        #expect(olderImport == .imported(olderCounts))
        guard case .decrypted = try await unit.read(message[0]) else {
            Issue.record("the first message stayed undecryptable: \(String(describing: try await unit.reason(of: message[0])))")
            return
        }
    }

    /// Every session the import does not take is counted with its reason: one naming no signing key, one naming a
    /// signing key that is not an Ed25519 key, one of another algorithm and one whose session key does not parse.
    /// Nothing is held or imported, and nothing goes uncounted.
    @Test func everyRefusedSessionIsCountedWithItsReason() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        let file = try ImportFile.write([
            try ImportFile.element(of: try Megolm.newOutbound(), createdBy: bob, in: unit.room, claimed: .none),
            try ImportFile.element(of: try Megolm.newOutbound(), createdBy: bob, in: unit.room, claimed: .invalid),
            try ImportFile.element(of: try Megolm.newOutbound(), createdBy: bob, in: unit.room, algorithm: "m.megolm.v2.aes-sha2"),
            try ImportFile.element(of: try Megolm.newOutbound(), createdBy: bob, in: unit.room, sessionKey: "bm90IGEga2V5"),
        ])

        // Act
        let outcome = try await ImportFile.run(file, on: unit)

        // Assert
        var expected = KeyImportCounts()
        expected.refused.noSigningKey = 1
        expected.refused.invalidSigningKey = 1
        expected.refused.unsupportedAlgorithm = 1
        expected.refused.unreadable = 1
        #expect(outcome == .imported(expected))
    }
}

/// Key export files for the import tests, and the import run chunk by chunk.
enum ImportFile {
    /// The passphrase every file is written with.
    static let passphrase = "held import"

    /// The signing key an element names.
    enum Claimed {
        /// The creating device's own.
        case creator
        /// None.
        case none
        /// 32 bytes that are not an Ed25519 key.
        case invalid
    }

    /// One exported session: `session` from index `from`, created by `creator`, filed under `room`.
    static func element(
        of session: MegolmOutboundState, createdBy creator: UnitCreator, in room: RoomId, from: UInt32 = 0, claimed: Claimed = .creator,
        algorithm: String = "m.megolm.v1.aes-sha2", sessionKey: String? = nil
    ) throws -> JSONValue {
        let exported = try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(from))
        let keyText = sessionKey ?? exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
        let claimedKeys: JSONValue =
            switch claimed {
            case .creator: ["ed25519": .string(creator.ed25519.base64)]
            case .none: [:]
            case .invalid: ["ed25519": .string(try UnitBackup.invalidEd25519())]
            }
        return [
            "algorithm": .string(algorithm), "room_id": .string(room.rawValue), "session_id": .string(session.sessionId.value),
            "sender_key": .string(creator.curve.base64), "sender_claimed_keys": claimedKeys, "session_key": .string(keyText),
            "forwarding_curve25519_key_chain": [],
        ]
    }

    /// A new key export file holding `elements`.
    static func write(_ elements: [JSONValue]) throws -> URL {
        let url = try TestScratch.newFolder(named: "keys").appending(path: "keys.txt", directoryHint: .notDirectory)
        var generator = SystemRandomNumberGenerator()
        var writer = try KeyExportWriter(passphrase: Passphrase(passphrase), rounds: 1_000, using: &generator)
        let file = try KeyFileWriter(creating: url)
        for element in elements {
            try file.append(try writer.write(session: SecretBytes(element.encoded())))
        }
        try file.append(try writer.finish())
        try file.close()
        return url
    }

    /// Imports `file` into `unit` as the drain runs the job, one chunk at a time, and returns how it ended.
    static func run(_ file: URL, on unit: DecryptionUnit) async throws -> KeyImportOutcome {
        let imports = KeyTransfers<KeyImportRequest, KeyImportOutcome>()
        let job = ImportKeysJob(imports: imports, decryption: unit.decryption)
        let ticket = imports.submit(KeyImportRequest(source: file, passphrase: Passphrase(passphrase)))
        while true {
            let planning: JobChunkPlanning<KeyImportPlan> = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let plan) = planning else {
                break
            }
            let output = try await job.compute(plan)
            _ = try await unit.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            job.committed(output)
        }
        guard case .finished(let outcome) = imports.status(of: ticket) else {
            throw ImportFileFailure.notFinished
        }
        return outcome
    }
}

/// Why an import test could not finish its import.
enum ImportFileFailure: Error {
    /// The job drained without finishing the import.
    case notFinished
}

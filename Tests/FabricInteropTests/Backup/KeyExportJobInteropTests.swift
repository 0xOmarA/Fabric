import CryptoKit
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The key export job's file read by matrix-nio's importer (EI 1.31; EI 4.1 level L1).
@Suite(.scratchDirectory, .serialized)
struct KeyExportJobInteropTests {
    /// Seven held sessions in three rooms are exported by `e2ee.exportKeys` through the job drain in pages of three
    /// (`KeyExportLimits`), so the file is written as two full pages and a partial one; nio's `import_keys` reads the
    /// file with the passphrase and holds exactly those sessions (room, ID, key at the first index, sender key and
    /// claimed key), and the job reports every session exported. `BatchLimitTests` pins the production page of 500.
    @Test func exportJobFileImportsIntoNio() async throws {
        // Arrange
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 0)
        let keys = try await core.keys()
        let planted = try await ExportFixture.plant(7, rooms: 3, on: core, keys: keys)
        let file = try TestScratch.newFolder(named: "export").appending(path: "fabric-keys.txt", directoryHint: .notDirectory)
        let exports = KeyTransfers<KeyExportRequest, KeyExportOutcome>()
        var jobs = DeferredJobRegistry()
        try jobs.register(ExportKeysJob(exports: exports, rounds: 1_000, limits: KeyExportLimits(sessionsPerChunk: 3)))
        let drain = JobDrain(writer: core.writer, readers: core.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource, jitter: .none)
        let ticket = exports.submit(KeyExportRequest(destination: file, passphrase: Passphrase("job export")))

        // Act
        _ = try await drain.drainAvailable()
        let nio = try await EIPeer.with(.nio) { nio in
            try await nio.send("import_keys", ["path": .string(file.path(percentEncoded: false)), "passphrase": "job export"])
        }

        // Assert
        guard case .finished(let outcome) = exports.status(of: ticket) else {
            Issue.record("the export did not finish")
            return
        }
        #expect(outcome == .exported(sessions: 7, skipped: 0))
        #expect(try nio.accepted())
        #expect(try nio.decode(Int.self, at: "count") == 7)
        #expect(try nio.decode(String.self, at: "digest") == ExportFixture.digest(planted))
    }
}

/// The sessions of the export test.
private enum ExportFixture {
    /// Plants `count` sessions spread over `rooms` rooms, created by the device with `keys`; returns the line
    /// nio's importer reports for each.
    static func plant(_ count: Int, rooms: Int, on core: CoreDevice, keys: CoreKeys) async throws -> [String] {
        let own = core.own
        let decryption = core.ingest.decryption
        let states = try (0..<count).map { _ in Megolm.inbound(fromOutbound: try Megolm.newOutbound()) }
        let roomIds = try (0..<rooms).map { try RoomId("!room\($0):fabric.test") }
        try await core.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: keys.curve25519, user: try txn.intern(own.user), claimedEd25519: keys.ed25519)
            var copies: [InboundCopy] = []
            for (index, state) in states.enumerated() {
                copies.append(
                    InboundCopy(
                        state: state, room: try txn.intern(roomIds[index % rooms]), sender: sender, provenance: .ownOutbound, sharedHistory: .notShared))
            }
            _ = try decryption.deliver(copies, in: &txn)
        }
        return try states.enumerated().map { index, state in
            let exported = try Megolm.export(state, at: state.firstKnownIndex).base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
            return [roomIds[index % rooms].rawValue, state.sessionId.value, exported, keys.curve25519.base64, keys.ed25519.base64].joined(separator: "|")
        }
    }

    /// The digest nio's peer computes over its lines: SHA-256 of the sorted lines joined by newlines, hex.
    static func digest(_ lines: [String]) -> String {
        SHA256.hash(data: Data(lines.sorted().joined(separator: "\n").utf8)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

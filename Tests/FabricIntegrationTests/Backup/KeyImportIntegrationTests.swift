import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A key import holds the same bytes and sessions for a file eight times larger (EI 1.31, 1.33; MEM-05), as exact
/// counts of the job's census meters: `e2ee.keyExportReader` (the file text the verifier and decryptor hold) and
/// `e2ee.importSessions` (elements decrypted and not yet merged by a committed transaction). It replaces the 300 MB
/// import whose footprint growth, sampled for half an hour in a child process, depended on the allocator.
///
/// Each export opens with four real sessions and continues with filler elements of exactly ten armoured lines each
/// (570 payload bytes, 770 bytes of text), which the import counts as undecodable: real sessions cost a Megolm session
/// each to write and to merge, and what is held depends only on the elements' sizes. The job reads pieces of 17
/// fillers' text (13,090 bytes) and merges 34 elements, two pieces, per transaction. Every chunk then reads the same
/// number of pieces and carries the same remainder from the first piece, so each batch has the same shape, and two
/// files whose filler counts differ by a multiple of 34 reach the same peaks: an import that held the file, a piece's
/// predecessors or the decoded batches would not. The files are 66 KB and 510 KB, about eight times larger, rather
/// than the production pieces' megabytes: the export's armour and JSON are parsed at about two megabytes a second in a
/// debug build, and what the proof needs is the ratio and that both files read many pieces of one shape.
@Suite(.serialized, .scratchDirectory)
struct KeyImportIntegrationTests {
    /// The readers' bytes.
    private static let reader = CensusName("e2ee.keyExportReader")
    /// The sessions held.
    private static let sessions = CensusName("e2ee.importSessions")
    /// The real sessions at the start of each export.
    private static let realSessions = 4
    /// Payload bytes of one filler element with its separating comma: ten 57-byte armour lines.
    private static let fillerPayload = 10 * 57
    /// Fillers per piece.
    private static let perPiece = 17
    /// The job's limits: a piece is exactly `perPiece` fillers' armoured text, a transaction two pieces' elements.
    private static let limits = KeyImportLimits(sessionsPerChunk: 2 * perPiece, pieceBytes: perPiece * 10 * 77)

    /// Exports of about 66 KB (81 fillers) and 510 KB (659 fillers, 34 pieces more) both import their four sessions
    /// and refuse every filler, the larger in exactly 17 more transactions; the readers' bytes and the elements held
    /// peak at the same values for both, at most one piece and one filler of text and two transactions' elements, and
    /// both meters end at zero.
    @Test func keyImportHoldsTheSamePeakBytesForAFileEightTimesLarger() async throws {
        // Arrange
        let fillers = [81, 81 + 34 * Self.perPiece]

        // Act
        var runs: [ImportRun] = []
        for count in fillers {
            runs.append(try await Self.importExport(fillers: count))
        }

        // Assert
        #expect(runs[1].bytes - runs[0].bytes == 34 * Self.limits.pieceBytes)
        #expect(runs.map(\.result) == fillers.map { ImportResult.imported(sessions: Self.realSessions, refused: $0) })
        #expect(runs.map(\.held) == [Int64(Self.realSessions), Int64(Self.realSessions)])
        #expect(runs[1].transactions - runs[0].transactions == 17)
        #expect(runs[0].reader == runs[1].reader)
        #expect(runs[0].sessions == runs[1].sessions)
        #expect(runs[0].reader.current == 0 && runs[0].reader.imbalances == 0)
        #expect(runs[0].reader.peak > 0 && runs[0].reader.peak <= Self.limits.pieceBytes + 10 * 77)
        #expect(runs[0].sessions.current == 0 && runs[0].sessions.imbalances == 0)
        #expect(runs[0].sessions.peak >= Self.limits.sessionsPerChunk && runs[0].sessions.peak <= 2 * Self.limits.sessionsPerChunk)
    }

    /// Writes an export of the real sessions and `fillers` filler elements, imports it within the test's limits and
    /// reports what the import held, merged and ended with.
    private static func importExport(fillers: Int) async throws -> ImportRun {
        let harness = try await ImportHarness.create()
        let bytes = try writeExport(to: harness.file, fillers: fillers, sender: harness.keys)
        let census = ResourceCensus.standalone()
        let jobs = try harness.jobs(limits: limits, census: census)
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = try #require(harness.outcome(of: ticket))
        return ImportRun(
            bytes: bytes, result: ImportResult(outcome), held: try await ImportFixture.heldCount(in: harness.store),
            transactions: harness.merges.all.count, reader: census.heldBytes(reader).reading, sessions: census.heldBytes(sessions).reading)
    }

    /// Writes the export: the real sessions claimed by `sender`, then `fillers` filler elements; returns the file's size.
    private static func writeExport(to url: URL, fillers: Int, sender: DeviceKeyPair) throws -> Int {
        var generator = SystemRandomNumberGenerator()
        var writer = try KeyExportWriter(passphrase: Passphrase(ImportHarness.passphrase), rounds: 1_000, using: &generator)
        let file = try KeyFileWriter(creating: url)
        var bytes = 0
        for _ in 0..<realSessions {
            let text = try writer.write(session: try realSession(sender: sender))
            try file.append(text)
            bytes += text.count
        }
        let filler = SecretBytes(Array(#"{"filler":""#.utf8) + Array(repeating: UInt8(ascii: "x"), count: fillerPayload - 14) + Array(#""}"#.utf8))
        for _ in 0..<fillers {
            let text = try writer.write(session: filler)
            try file.append(text)
            bytes += text.count
        }
        let trailer = try writer.finish()
        try file.append(trailer)
        try file.close()
        return bytes + trailer.count
    }

    /// One new Megolm session of the import room, exported at its first index and claimed by `sender`.
    private static func realSession(sender: DeviceKeyPair) throws -> SecretBytes {
        let state = Megolm.inbound(fromOutbound: try Megolm.newOutbound())
        let exported = try Megolm.export(state, at: state.firstKnownIndex)
        let element: JSONValue = [
            "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(ImportFixture.room), "session_id": .string(state.sessionId.value),
            "sender_key": .string(sender.curve25519.base64), "sender_claimed_keys": ["ed25519": .string(sender.ed25519.base64)],
            "session_key": .string(exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }), "forwarding_curve25519_key_chain": [],
        ]
        return SecretBytes(element.encoded())
    }
}

/// What one import read, held and ended with.
private struct ImportRun {
    /// The export's size in bytes.
    let bytes: Int
    /// How it ended.
    let result: ImportResult
    /// Sessions the store holds afterwards.
    let held: Int64
    /// Transactions the job committed.
    let transactions: Int
    /// The readers' bytes.
    let reader: HeldReading
    /// The elements held.
    let sessions: HeldReading
}

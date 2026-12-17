import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Import a mix of usable and malformed sessions at two sizes.
@Suite(.serialized, .scratchDirectory)
struct KeyImportIntegrationTests {
    /// The real sessions at the start of each export.
    private static let realSessions = 4
    /// Payload bytes of one filler element with its separating comma: ten 57-byte armour lines.
    private static let fillerPayload = 10 * 57
    /// Fillers per piece.
    private static let perPiece = 17
    /// The job's limits: a piece is exactly `perPiece` fillers' armoured text, a transaction two pieces' elements.
    private static let limits = KeyImportLimits(sessionsPerChunk: 2 * perPiece, pieceBytes: perPiece * 10 * 77)

    @Test func keyImportSkipsMalformedRecordsAndMergesInBoundedBatches() async throws {
        let fillers = [81, 81 + 34 * Self.perPiece]

        var runs: [ImportRun] = []
        for count in fillers {
            runs.append(try await Self.importExport(fillers: count))
        }

        #expect(runs[1].bytes - runs[0].bytes == 34 * Self.limits.pieceBytes)
        #expect(runs.map(\.result) == fillers.map { ImportResult.imported(sessions: Self.realSessions, refused: $0) })
        #expect(runs.map(\.held) == [Int64(Self.realSessions), Int64(Self.realSessions)])
        #expect(runs[1].transactions - runs[0].transactions == 17)
    }

    /// Writes an export of the real sessions and `fillers` filler elements, imports it within the test's limits and
    /// reports what the import held, merged and ended with.
    private static func importExport(fillers: Int) async throws -> ImportRun {
        let harness = try await ImportHarness.create()
        let bytes = try writeExport(to: harness.file, fillers: fillers, sender: harness.keys)
        let jobs = try harness.jobs(limits: limits)
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = try #require(harness.outcome(of: ticket))
        return ImportRun(
            bytes: bytes, result: ImportResult(outcome), held: try await ImportFixture.heldCount(in: harness.store),
            transactions: harness.merges.all.count)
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
}

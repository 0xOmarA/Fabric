import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A key import through `e2ee.importKeys` in the default integration suite (C72; EI 1.31, 1.21, 1.33): the job, the
/// merge, the provenance and the per-transaction batching of the 300 MB `long` run (`KeyImportFootprintLongTests`),
/// at a size every run can afford. Measured in an exit-test child, because the other suites of the target share
/// this process; serialized so only one child runs at a time.
@Suite(.serialized, .scratchDirectory)
struct KeyImportIntegrationTests {
    /// An 8 MB export of 12,000 unique sessions, written by `KeyExportWriter`, is imported by `ImportKeysJob` through
    /// a drain: the import finishes with every session imported and none refused, the store holds every session
    /// with provenance `imported(.keyExport)`, every transaction of the job merges at most 500 sessions (all but the
    /// last exactly 500, together every session), and the import raises the child's footprint high-water mark by
    /// less than 12 MB (5.1 to 5.8 MB measured). A 256 KiB piece of the file holds a few hundred sessions, so a job
    /// that merged every session of the last piece it read put more than 500 in one transaction; holding the file or
    /// its plaintext would add about 14 MB. Weaker oracles: the file is Fabric's own writer's (the format is checked
    /// against nio and the spec by W1.3's export interop tests), and the footprint is the process's own lifetime
    /// maximum of `phys_footprint` (`BacklogPeak`, read in-process); the 300 MB run in `long` checks EI 1.33's
    /// ceiling itself.
    @Test(.timeLimit(.minutes(10)))
    func scaledImportMergesEverySessionInTransactionsOfAtMost500() async throws {
        // Arrange
        let marker = ScaledImportWorkload.reportMarker

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let report = try await ScaledImportWorkload.run()
            print(ScaledImportWorkload.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(marker) })
        let report = try JSONDecoder().decode(ScaledImportReport.self, from: Data(line.dropFirst(marker.count).utf8))

        // Assert
        #expect(report.finished)
        #expect(report.written >= 10_000)
        #expect(report.imported == report.written)
        #expect(report.refused == 0)
        #expect(report.held == Int64(report.written))
        #expect(report.fromKeyExport == report.written)
        #expect(report.merges.allSatisfy { $0 <= Int64(ImportKeysJob.sessionsPerChunk) }, "merges per transaction: \(report.merges)")
        #expect(report.merges.dropLast().allSatisfy { $0 == Int64(ImportKeysJob.sessionsPerChunk) }, "merges per transaction: \(report.merges)")
        #expect(report.merges.reduce(0, +) == Int64(report.written))
        #expect(report.growth < 12_000_000, "footprint high-water mark rose by \(report.growth) bytes")
    }
}

/// The scaled import, run in an exit-test child: it writes the export, imports it with a drain whose only job is
/// `ImportKeysJob` behind `MergeCountingImportJob`, and prints a `ScaledImportReport` behind `reportMarker`.
enum ScaledImportWorkload {
    /// The size of the export file.
    static let fileBytes: UInt64 = 8 * 1024 * 1024
    /// The prefix of the report line the child prints.
    static let reportMarker = "key-import-report="
    /// The export's passphrase.
    static let passphrase = "scaled import"

    /// Writes the export, imports it, and reports what the import did.
    static func run() async throws -> ScaledImportReport {
        try await withScratchDirectory(named: "key-import") { folder in
            let account = try AccountKey("0123456789abcdef0123456789abcdef")
            let store = try await E2EEStore.create(account: account)
            let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: account)
            let keys = try await ImportFixture.prepare(store, own: own)
            let file = folder.appending(path: "keys.txt", directoryHint: .notDirectory)
            let written = try ImportFixture.writeExport(to: file, bytes: fileBytes, sender: keys, passphrase: Passphrase(passphrase))
            let imports = KeyTransfers<KeyImportRequest, KeyImportOutcome>()
            let decryption = DecryptionService(device: own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
            let merges = MergeRecord()
            var jobs = DeferredJobRegistry()
            try jobs.register(MergeCountingImportJob(job: ImportKeysJob(imports: imports, decryption: decryption), merges: merges))
            let drain = JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .app, jitter: .none)
            let ticket = imports.submit(KeyImportRequest(source: file, passphrase: Passphrase(passphrase)))
            let probe = BacklogPeak()
            let baseline = try probe.peak()
            _ = try await drain.drainAvailable()
            let peak = try probe.peak()
            let counts: KeyImportCounts? =
                switch imports.status(of: ticket) {
                case .finished(.imported(let counts)): counts
                case .finished(.failed), .waiting, .unknown: nil
                }
            return ScaledImportReport(
                written: written.sessions, finished: counts != nil, imported: counts?.imported ?? 0,
                refused: counts.map { $0.skipped + $0.rejected + $0.undecodable + $0.unattributable } ?? 0,
                held: try await ImportFixture.heldCount(in: store), fromKeyExport: try await keyExportCopies(in: store), merges: merges.all,
                baseline: baseline, peak: peak)
        }
    }

    /// How many held sessions carry provenance `imported(.keyExport)`.
    private static func keyExportCopies(in store: E2EEStore) async throws -> Int {
        try await store.read { txn throws(StoreFailure) in
            var matching = 0
            for text in try txn.query(InboundSessionIds.all, NoBindings()) {
                guard let key = try? Ed25519PublicKey(base64: text),
                    case .found(let stored) = try InboundMegolmStore.session(FabricCrypto.MegolmSessionId(signingKey: key), in: txn),
                    try SessionProvenance(stored: stored.provenance) == .imported(.keyExport)
                else {
                    continue
                }
                matching += 1
            }
            return matching
        }
    }
}

/// What the child saw.
struct ScaledImportReport: Codable, Sendable {
    /// Sessions in the file.
    let written: Int
    /// Whether the import finished with every session handled.
    let finished: Bool
    /// Sessions the import reported imported.
    let imported: Int
    /// Sessions it reported skipped, rejected, undecodable or without a known sender.
    let refused: Int
    /// Sessions the store holds afterwards.
    let held: Int64
    /// Held sessions whose provenance is `imported(.keyExport)`.
    let fromKeyExport: Int
    /// Sessions each of the job's transactions added, in commit order.
    let merges: [Int64]
    /// The footprint's lifetime maximum before the import.
    let baseline: UInt64
    /// The footprint's lifetime maximum after it.
    let peak: UInt64

    /// How far the import raised the high-water mark.
    var growth: UInt64 { peak - min(peak, baseline) }
}

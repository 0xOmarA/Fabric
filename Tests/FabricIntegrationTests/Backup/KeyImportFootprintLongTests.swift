import Darwin
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricWork
import Foundation
import Testing

/// A key import of a 300 MB export file (C72; EI 1.31, 1.33 "Key import of a 300 MB export: resident memory under
/// 150 MB above baseline, constant over the file"). Long: generating and importing about 700,000 sessions takes
/// minutes, so it runs in `scripts/test.sh long`; `KeyImportIntegrationTests` runs a scaled import through the same
/// job and fixture in the default integration suite. Measured in a `FootprintChild`, because the other long suites
/// of the target (`MediaTransferLongTests`) share this process and move its footprint.
@Suite(.serialized)
struct KeyImportFootprintLongTests {
    /// The size of the export file.
    static let fileBytes: UInt64 = 300 * 1024 * 1024
    /// The largest footprint growth allowed (EI 1.33).
    static let footprintBudget: UInt64 = 150 << 20

    /// A 300 MB key export of unique sessions, written by `KeyExportWriter` with a small round count, is imported
    /// by `e2ee.importKeys` in a child process: every session is imported, and the child's physical footprint,
    /// sampled every half second, never grows by 150 MB or more over its value before the import (both passes
    /// stream the file in 256 KiB pieces and merge 500 sessions per transaction). Weaker oracle: the file is
    /// Fabric's own writer's; the format itself is checked against nio and the spec by W1.3's export interop tests.
    @Test(.timeLimit(.minutes(120)))
    func importOf300MBStaysUnderMemoryCeiling() async throws {
        // Arrange
        let workload = FootprintWorkload.keyImport300MB

        // Act
        let report = try await FootprintChild.measure(workload)

        // Assert
        guard case .measured(let measurement) = report else {
            Issue.record("the import child measured nothing: \(report)")
            return
        }
        guard case .imported(let counts) = measurement.outcome else {
            Issue.record("the import child reported \(measurement.outcome)")
            return
        }
        #expect(measurement.process != getpid())
        #expect(counts.finished)
        #expect(counts.imported == counts.written)
        #expect(counts.refused == 0)
        #expect(counts.held == Int64(counts.written))
        #expect(counts.bytes >= Self.fileBytes)
        #expect(
            measurement.peak < measurement.baseline + Self.footprintBudget,
            "the footprint grew by \(measurement.growth) bytes over a baseline of \(measurement.baseline)")
    }
}

/// The 300 MB import, run in a `FootprintChild`: it writes the export, imports it with a drain whose only job is
/// `ImportKeysJob`, and measures the drain with a `FootprintSampler`.
enum KeyImportLongWorkload {
    /// The export's passphrase.
    static let passphrase = "long import"

    /// Writes the export, imports it, and returns the footprint of the import with its counts.
    static func run() async throws -> FootprintMeasurement {
        try await withScratchDirectory(named: "key-import-long") { folder in
            let account = try AccountKey("0123456789abcdef0123456789abcdef")
            let store = try await E2EEStore.create(account: account)
            let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: account)
            let keys = try await ImportFixture.prepare(store, own: own)
            let file = folder.appending(path: "keys.txt", directoryHint: .notDirectory)
            let written = try ImportFixture.writeExport(
                to: file, bytes: KeyImportFootprintLongTests.fileBytes, sender: keys, passphrase: Passphrase(passphrase))
            let imports = KeyTransfers<KeyImportRequest, KeyImportOutcome>()
            let decryption = DecryptionService(device: own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
            var jobs = DeferredJobRegistry()
            try jobs.register(ImportKeysJob(imports: imports, decryption: decryption))
            let drain = JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .app, jitter: .none)
            let ticket = imports.submit(KeyImportRequest(source: file, passphrase: Passphrase(passphrase)))
            let probe = FootprintSampler()
            let baseline = try probe.physicalFootprint()
            let peak = try await probe.peak(during: { try await drain.drainAvailable() })
            let counts: KeyImportCounts? =
                switch imports.status(of: ticket) {
                case .finished(.imported(let counts)): counts
                case .finished(.failed), .waiting, .unknown: nil
                }
            let outcome = KeyImportLongCounts(
                written: written.sessions, bytes: written.bytes, finished: counts != nil, imported: counts?.imported ?? 0,
                refused: counts.map { $0.skipped + $0.rejected + $0.undecodable + $0.unattributable } ?? 0,
                held: try await ImportFixture.heldCount(in: store))
            return FootprintMeasurement(baseline: baseline, peak: peak.footprint, outcome: .imported(outcome))
        }
    }
}

/// What the 300 MB import did.
struct KeyImportLongCounts: Codable, Sendable, Equatable {
    /// Sessions in the file.
    let written: Int
    /// The file's size in bytes.
    let bytes: UInt64
    /// Whether the import finished with the counts below.
    let finished: Bool
    /// Sessions the import reported imported.
    let imported: Int
    /// Sessions it reported skipped, rejected, undecodable or without a known sender.
    let refused: Int
    /// Sessions the store holds afterwards.
    let held: Int64
}

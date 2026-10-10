import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A key import of a 300 MB export file (C72; EI 1.31, 1.33 "Key import of a 300 MB export: resident memory under
/// 150 MB above baseline, constant over the file"). Long: generating and importing about 700,000 sessions takes
/// minutes, so it runs in `scripts/test.sh long`; `KeyImportIntegrationTests` runs a scaled import through the same
/// job and fixture in the default integration suite.
@Suite(.scratchDirectory, .serialized)
struct KeyImportFootprintLongTests {
    /// The size of the export file.
    static let fileBytes: UInt64 = 300 * 1024 * 1024
    /// The largest footprint growth allowed (EI 1.33).
    static let footprintBudget: UInt64 = 150 << 20

    /// A 300 MB key export of unique sessions, written by `KeyExportWriter` with a small round count, is imported
    /// by `e2ee.importKeys`: every session is imported, and the test process's physical footprint, sampled every
    /// half second, never grows by 150 MB or more over its value before the import (both passes stream the file
    /// in 256 KiB pieces and merge 500 sessions per transaction). Weaker oracle: the file is Fabric's own writer's;
    /// the format itself is checked against nio and the spec by W1.3's export interop tests.
    @Test(.timeLimit(.minutes(120)))
    func importOf300MBStaysUnderMemoryCeiling() async throws {
        // Arrange
        let store = try await E2EEStore.create(account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let keys = try await ImportFixture.prepare(store, own: own)
        let file = try TestScratch.newFolder(named: "export").appending(path: "keys.txt", directoryHint: .notDirectory)
        let written = try ImportFixture.writeExport(to: file, bytes: Self.fileBytes, sender: keys, passphrase: Passphrase("long import"))
        let imports = KeyTransfers<KeyImportRequest, KeyImportOutcome>()
        let decryption = DecryptionService(device: own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
        var jobs = DeferredJobRegistry()
        try jobs.register(ImportKeysJob(imports: imports, decryption: decryption))
        let drain = JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .app, jitter: .none)
        let ticket = imports.submit(KeyImportRequest(source: file, passphrase: Passphrase("long import")))
        let probe = FootprintSampler()
        let baseline = try probe.physicalFootprint()

        // Act
        let peak = try await probe.peak(during: { try await drain.drainAvailable() })

        // Assert
        let held = try await ImportFixture.heldCount(in: store)
        let outcome = imports.status(of: ticket)
        guard case .finished(.imported(let counts)) = outcome else {
            Issue.record("the import did not finish: \(outcome)")
            return
        }
        #expect(counts.imported == written.sessions)
        #expect(counts.rejected + counts.undecodable + counts.unattributable == 0)
        #expect(held == Int64(written.sessions))
        #expect(written.bytes >= Self.fileBytes)
        #expect(peak.footprint < baseline + Self.footprintBudget)
    }
}

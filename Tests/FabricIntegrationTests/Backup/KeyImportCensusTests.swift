import FabricCore
import FabricE2EE
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// `e2ee.importKeys`'s census meters (backbone 6.4, CR-W13-70): the file bytes its readers hold
/// (`e2ee.keyExportReader`) and the sessions it holds until a committed transaction merged them (`e2ee.importSessions`)
/// rise while the import reads and are back at zero once it ended, whether it finished or failed.
@Suite(.serialized, .scratchDirectory)
struct KeyImportCensusTests {
    /// The readers' bytes.
    private static let reader = CensusName("e2ee.keyExportReader")
    /// The sessions held.
    private static let sessions = CensusName("e2ee.importSessions")

    /// Seven sessions in two pieces of just over half the file each, merged four per transaction: the first piece holds
    /// fewer than four, so the first chunk reads on and holds all seven (the second piece's sessions come only at the
    /// file's end), merges four and carries three; once the import finished both meters read zero, with no imbalance.
    /// `BatchLimitTests` pins the production limits.
    @Test func finishedImportReleasesTheBytesAndSessionsItHeld() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 7)
        let census = ResourceCensus.standalone()
        let jobs = try harness.jobs(limits: KeyImportLimits(sessionsPerChunk: 4, pieceBytes: Int(written.bytes / 2) + 1), census: census)

        // Act
        _ = harness.submit()
        try await harness.drain(jobs)

        // Assert
        #expect(census.heldBytes(Self.sessions).reading == HeldReading(current: 0, peak: 7, imbalances: 0))
        #expect(harness.merges.all == [4, 3])
        #expect(census.heldBytes(Self.reader).current == 0)
        #expect(census.heldBytes(Self.reader).peak > 0)
        #expect(census.heldBytes(Self.reader).reading.imbalances == 0)
    }

    /// A wrong passphrase ends the import in its first pass: the verifier's bytes were held while it read and nothing is
    /// held once the import failed.
    @Test func failedImportReleasesWhatItsFirstPassHeld() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 5)
        let census = ResourceCensus.standalone()
        let jobs = try harness.jobs(limits: ImportHarness.smallLimits(for: written), census: census)

        // Act
        _ = harness.submit(passphrase: "not the passphrase")
        try await harness.drain(jobs)

        // Assert
        #expect(census.heldBytes(Self.reader).current == 0)
        #expect(census.heldBytes(Self.reader).peak > 0)
        #expect(census.heldBytes(Self.sessions).reading == HeldReading(current: 0, peak: 0, imbalances: 0))
    }
}

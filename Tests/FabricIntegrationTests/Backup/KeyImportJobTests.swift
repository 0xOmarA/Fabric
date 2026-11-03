import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// How `e2ee.importKeys` (EI 1.31) ends and batches small exports: the sessions of the piece holding the footer are
/// carried past the 500 of a batch, a wrong passphrase or an altered file merges nothing, a file changed between
/// the passes ends with `fileChanged` and what was merged, and a batch whose transaction fails after the job's
/// commit returned is offered again and reported only once stored (CR-W8-9). Each test runs the job through a
/// drain, as the owner does, behind `MergeCountingImportJob`.
@Suite(.serialized, .scratchDirectory)
struct KeyImportJobTests {
    /// 680 sessions (about 731 bytes each in the file) take two 256 KiB pieces, and the decryptor yields the second
    /// piece's sessions (the piece holding the footer) only once the file's end is read: the first chunk reads the
    /// end and holds 680 sessions, merges 500 and carries 180, so the batch is not the last although the file was
    /// read to its end. The import merges 500, then 180, and finishes with all 680. A job that called the batch read
    /// at the file's end the last would report 500 and drop the 180 it carried.
    @Test
    func lastPieceOverflowingTheBatchCarriesItsSessionsToAFinalBatch() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 680)
        try #require(written.bytes > UInt64(KeyImportLimits.standard.pieceBytes) && written.bytes < 2 * UInt64(KeyImportLimits.standard.pieceBytes))
        let jobs = try harness.jobs()

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        #expect(outcome.map(ImportResult.init) == .imported(sessions: 680, refused: 0))
        #expect(held == 680)
        #expect(harness.merges.all == [500, 180])
    }

    /// The right file opened with the wrong passphrase fails the HMAC check of the first pass, before a single
    /// session is decrypted: the import ends with `notAnIntactExport(badMac)` and nothing merged, the store holds no
    /// session, and no transaction of the job added one (the abandoned chunk commits an empty one).
    @Test
    func wrongPassphraseEndsTheImportBeforeAnySessionIsMerged() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        _ = try harness.writeExport(sessions: 700)
        let jobs = try harness.jobs()

        // Act
        let ticket = harness.submit(passphrase: "not the passphrase")
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        #expect(outcome.map(ImportResult.init) == .failed(.notAnIntactExport(.badMac), merged: 0))
        #expect(held == 0)
        #expect(harness.merges.all.reduce(0, +) == 0)
    }

    /// One Base64 character in the middle of the ciphertext is changed before the import: the HMAC of the first
    /// pass no longer matches, so the import ends with `notAnIntactExport(badMac)` and nothing merged, although the
    /// sessions before the change would decrypt. A job that trusted plaintext before the whole file's HMAC was
    /// checked would merge those sessions and end with `fileChanged`.
    @Test
    func alteredFileEndsTheImportBeforeAnySessionIsMerged() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        _ = try harness.writeExport(sessions: 1_500)
        try ImportFixture.alterCharacter(of: harness.file, at: try ImportFixture.ciphertextOffset(of: harness.file))
        let jobs = try harness.jobs()

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        #expect(outcome.map(ImportResult.init) == .failed(.notAnIntactExport(.badMac), merged: 0))
        #expect(held == 0)
        #expect(harness.merges.all.reduce(0, +) == 0)
    }

    /// 1,500 sessions take more than four pieces; once the first batch committed, a Base64 character of the HMAC
    /// trailer is changed in place, where the second pass has not read yet. The second pass reaches the end with a
    /// trailer that differs from the verified one: the import ends with `fileChanged`, and the counts it reports
    /// are exactly what its committed transactions merged (at least the first batch, never the whole file).
    @Test
    func fileChangedBetweenThePassesEndsWithFileChangedAndTheCountsMergedSoFar() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 1_500)
        try #require(written.bytes > 4 * UInt64(KeyImportLimits.standard.pieceBytes))
        let file = harness.file
        let trailer = try ImportFixture.trailerOffset(of: file)
        let alteration = Alteration()
        let jobs = try harness.jobs(
            interference: ImportInterference(afterFirstCommit: { alteration.record { try ImportFixture.alterCharacter(of: file, at: trailer) } }))

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        let merged = harness.merges.all.reduce(0, +)
        #expect(alteration.succeeded)
        #expect(outcome.map(ImportResult.init) == .failed(.fileChanged, merged: Int(merged)))
        #expect(merged >= 500 && merged < 1_500, "merged \(merged)")
        #expect(held == merged)
    }

    /// 300 sessions make one batch, the last. Its first transaction fails after the job's commit returned, as a
    /// writer whose commit fails would: the drain ends with the import still waiting and the store holding nothing.
    /// The next drain offers the same batch again, which commits, and only then is the import reported
    /// `imported` with 300 sessions. A job that finished the import inside the transaction body would report 300
    /// imported while the store held none.
    @Test
    func lastBatchWhoseTransactionFailsAfterTheCommitBodyIsOfferedAgainAndOnlyThenReported() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        _ = try harness.writeExport(sessions: 300)
        let jobs = try harness.jobs(interference: ImportInterference(failing: [0]))

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let afterFailure = harness.outcome(of: ticket)
        let heldAfterFailure = try await ImportFixture.heldCount(in: harness.store)
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        #expect(afterFailure == nil)
        #expect(heldAfterFailure == 0)
        #expect(outcome.map(ImportResult.init) == .imported(sessions: 300, refused: 0))
        #expect(held == 300)
        #expect(harness.merges.all == [300])
    }

    /// 700 sessions make a batch of 500 and a last one of 200. The first batch's transaction fails after the job's
    /// commit returned; the next drain offers the same 500 again, then the 200: the store holds all 700, the two
    /// committed transactions merged 500 and 200, and the import reports 700. A job that let the failed batch go
    /// would hold only 200 and still report 700.
    @Test
    func earlierBatchWhoseTransactionFailsAfterTheCommitBodyIsOfferedAgain() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        _ = try harness.writeExport(sessions: 700)
        let jobs = try harness.jobs(interference: ImportInterference(failing: [0]))

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        #expect(outcome.map(ImportResult.init) == .imported(sessions: 700, refused: 0))
        #expect(held == 700)
        #expect(harness.merges.all == [500, 200])
    }
}

/// One import's store, file and request queue, for the job's own tests.
struct ImportHarness: Sendable {
    /// The passphrase the export is written with.
    static let passphrase = "import job"

    /// The store the import merges into.
    let store: E2EEStore
    /// The device every exported session claims.
    let keys: DeviceKeyPair
    /// This device.
    let own: OwnDevice
    /// The export file.
    let file: URL
    /// The user's import requests.
    let imports = KeyTransfers<KeyImportRequest, KeyImportOutcome>()
    /// Sessions added per committed transaction.
    let merges = MergeRecord()

    /// A store with this device's account and device row, and the path of an export not written yet.
    static func create() async throws -> ImportHarness {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: account)
        let keys = try await ImportFixture.prepare(store, own: own)
        let file = try TestScratch.newFolder(named: "export").appending(path: "keys.txt", directoryHint: .notDirectory)
        return ImportHarness(store: store, keys: keys, own: own, file: file)
    }

    /// Writes the export with exactly `sessions` sessions.
    func writeExport(sessions: Int) throws -> WrittenExport {
        try ImportFixture.writeExport(to: file, sessions: sessions, sender: keys, passphrase: Passphrase(Self.passphrase))
    }

    /// The registry holding one `ImportKeysJob` behind `MergeCountingImportJob`; every drain of the test uses it,
    /// so the job keeps its import between drains as one owner's job does. The job reads and merges within `limits`
    /// and meters what it holds in `census`.
    func jobs(
        interference: ImportInterference = ImportInterference(), limits: KeyImportLimits = .standard, census: ResourceCensus = .standalone()
    ) throws -> DeferredJobRegistry {
        let decryption = DecryptionService(device: own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
        var jobs = DeferredJobRegistry()
        try jobs.register(
            MergeCountingImportJob(
                job: ImportKeysJob(imports: imports, decryption: decryption, limits: limits, census: census), merges: merges,
                interference: interference))
        return jobs
    }

    /// Asks for the import of the file with `passphrase`.
    func submit(passphrase: String = Self.passphrase) -> KeyTransferTicket {
        imports.submit(KeyImportRequest(source: file, passphrase: Passphrase(passphrase)))
    }

    /// Runs a new drain of `jobs` until it is drained or waiting out a failure's backoff.
    func drain(_ jobs: DeferredJobRegistry) async throws {
        _ = try await JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .app, time: .system, jitter: .none).drainAvailable()
    }

    /// The import's outcome once it finished; nil while it waits.
    func outcome(of ticket: KeyTransferTicket) -> KeyImportOutcome? {
        switch imports.status(of: ticket) {
        case .finished(let outcome): outcome
        case .waiting, .unknown: nil
        }
    }
}

/// A key import's outcome in the terms the tests compare: sessions imported and refused, or the failure and what
/// was merged before it.
enum ImportResult: Equatable {
    /// Finished: imported sessions, and those skipped, rejected, undecodable or without a known sender.
    case imported(sessions: Int, refused: Int)
    /// Stopped with `failure` after merging `merged` sessions, every merge counted (imported or refused).
    case failed(KeyImportFailure, merged: Int)

    /// The result of `outcome`.
    init(_ outcome: KeyImportOutcome) {
        switch outcome {
        case .imported(let counts):
            self = .imported(sessions: counts.imported, refused: counts.skipped + counts.rejected + counts.undecodable + counts.unattributable)
        case .failed(let failure, let counts):
            self = .failed(failure, merged: counts.imported + counts.skipped + counts.rejected + counts.undecodable + counts.unattributable)
        }
    }
}

/// Whether the file alteration a test runs from inside the drain succeeded, so a failed alteration fails the test
/// instead of passing for the wrong reason.
final class Alteration: Sendable {
    /// Whether the alteration ran without throwing.
    private let done = Mutex(false)

    /// Runs `alter` and records whether it succeeded.
    func record(_ alter: () throws -> Void) {
        let succeeded = (try? alter()) != nil
        done.withLock { $0 = succeeded }
    }

    /// Whether the alteration succeeded.
    var succeeded: Bool { done.withLock { $0 } }
}

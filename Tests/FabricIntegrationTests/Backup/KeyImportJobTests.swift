import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// How `e2ee.importKeys` (EI 1.31) ends and batches small exports: the sessions of the piece holding the footer are
/// carried past a full batch, a wrong passphrase or an altered file merges nothing, a file changed between the passes
/// ends with `fileChanged` and what was merged, and a batch whose transaction fails after the job's commit returned is
/// offered again and reported only once stored (CR-W8-9). Each test runs the job through a drain, as the owner does,
/// behind `MergeCountingImportJob`, with injected limits of a few sessions per transaction and pieces of about one
/// session, so every boundary is crossed with at most ten sessions; `BatchLimitTests` pins the production limits.
@Suite(.serialized, .scratchDirectory)
struct KeyImportJobTests {
    /// Five sessions, merged four per transaction, read in pieces of 60% of the file: the first piece holds fewer than
    /// four sessions, and the decryptor yields the second piece's sessions (the piece holding the footer) only once the
    /// file's end is read. So the first chunk reads the end and holds five sessions, merges four and carries one: the
    /// batch is not the last although the file was read to its end. The import merges 4, then 1, and finishes with all
    /// five. A job that called the batch read at the file's end the last would report four and drop the one it carried.
    @Test
    func lastPieceOverflowingTheBatchCarriesItsSessionsToAFinalBatch() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 5)
        let limits = KeyImportLimits(sessionsPerChunk: 4, pieceBytes: Int(written.bytes * 6 / 10))
        try #require(written.bytes > UInt64(limits.pieceBytes) && written.bytes < 2 * UInt64(limits.pieceBytes))
        let jobs = try harness.jobs(limits: limits)

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        #expect(outcome.map(ImportResult.init) == .imported(sessions: 5, refused: 0))
        #expect(held == 5)
        #expect(harness.merges.all == [4, 1])
    }

    /// An export of eight or nine sessions, merged four per transaction and read in pieces of about three sessions,
    /// so the second piece read takes the held sessions past the batch: every transaction but the last merges exactly
    /// four, the last the remainder (none for eight, which is two whole batches), and together they merge every
    /// session once. The import finishes with every session imported and none refused, and the store holds each one
    /// with provenance `imported(.keyExport)` (EI 1.21, 1.31). A job that merged every session of the pieces it read,
    /// or one more than the batch, fails the batch shape; `BatchLimitTests` pins the production batch of 500.
    @Test(arguments: [ImportBatchShape(sessions: 8, merges: [4, 4]), ImportBatchShape(sessions: 9, merges: [4, 4, 1])])
    func importMergesInTransactionsOfExactlyTheInjectedChunk(shape: ImportBatchShape) async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: shape.sessions)
        let limits = KeyImportLimits(sessionsPerChunk: 4, pieceBytes: Int(written.bytes) * 3 / written.sessions)
        let jobs = try harness.jobs(limits: limits)

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)
        let fromKeyExport = try await ImportFixture.keyExportCopies(in: harness.store)

        // Assert
        #expect(outcome.map(ImportResult.init) == .imported(sessions: shape.sessions, refused: 0))
        #expect(held == Int64(shape.sessions))
        #expect(fromKeyExport == shape.sessions)
        #expect(harness.merges.all == shape.merges)
    }

    /// The right file opened with the wrong passphrase fails the HMAC check of the first pass, before a single
    /// session is decrypted: the import ends with `notAnIntactExport(badMac)` and nothing merged, the store holds no
    /// session, and no transaction of the job added one (the abandoned chunk commits an empty one).
    @Test
    func wrongPassphraseEndsTheImportBeforeAnySessionIsMerged() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 5)
        let jobs = try harness.jobs(limits: ImportHarness.smallLimits(for: written))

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

    /// One Base64 character in the middle of the ciphertext of a six-session file read in pieces of about one session
    /// is changed before the import: the HMAC of the first pass no longer matches, so the import ends with
    /// `notAnIntactExport(badMac)` and nothing merged, although the sessions in the pieces before the change would
    /// decrypt. A job that trusted plaintext before the whole file's HMAC was checked would merge those sessions and
    /// end with `fileChanged`.
    @Test
    func alteredFileEndsTheImportBeforeAnySessionIsMerged() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 6)
        let limits = ImportHarness.smallLimits(for: written)
        try #require(written.bytes > 4 * UInt64(limits.pieceBytes))
        try ImportFixture.alterCharacter(of: harness.file, at: try ImportFixture.ciphertextOffset(of: harness.file))
        let jobs = try harness.jobs(limits: limits)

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

    /// Eight sessions, merged two per transaction, take more than four pieces; once the first batch committed, a
    /// Base64 character of the HMAC trailer is changed in place, where the second pass has not read yet. The second
    /// pass reaches the end with a trailer that differs from the verified one: the import ends with `fileChanged`, and
    /// the counts it reports are exactly what its committed transactions merged (at least the first batch, never the
    /// whole file).
    @Test
    func fileChangedBetweenThePassesEndsWithFileChangedAndTheCountsMergedSoFar() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 8)
        let limits = ImportHarness.smallLimits(for: written)
        try #require(written.bytes > 4 * UInt64(limits.pieceBytes))
        let file = harness.file
        let trailer = try ImportFixture.trailerOffset(of: file)
        let alteration = Alteration()
        let jobs = try harness.jobs(
            interference: ImportInterference(afterFirstCommit: { alteration.record { try ImportFixture.alterCharacter(of: file, at: trailer) } }),
            limits: limits)

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        let merged = harness.merges.all.reduce(0, +)
        #expect(alteration.succeeded)
        #expect(outcome.map(ImportResult.init) == .failed(.fileChanged, merged: Int(merged)))
        #expect(merged >= Int64(limits.sessionsPerChunk) && merged < 8, "merged \(merged)")
        #expect(held == merged)
    }

    /// Three sessions make one batch of four, the last. Its first transaction fails after the job's commit returned, as
    /// a writer whose commit fails would: the drain ends with the import still waiting and the store holding nothing.
    /// The next drain offers the same batch again, which commits, and only then is the import reported `imported` with
    /// three sessions. A job that finished the import inside the transaction body would report three imported while
    /// the store held none.
    @Test
    func lastBatchWhoseTransactionFailsAfterTheCommitBodyIsOfferedAgainAndOnlyThenReported() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 3)
        let jobs = try harness.jobs(
            interference: ImportInterference(failing: [0]),
            limits: KeyImportLimits(sessionsPerChunk: 4, pieceBytes: ImportHarness.smallLimits(for: written).pieceBytes))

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
        #expect(outcome.map(ImportResult.init) == .imported(sessions: 3, refused: 0))
        #expect(held == 3)
        #expect(harness.merges.all == [3])
    }

    /// Five sessions make a batch of three and a last one of two. The first batch's transaction fails after the job's
    /// commit returned; the next drain offers the same three again, then the two: the store holds all five, the two
    /// committed transactions merged 3 and 2, and the import reports five. A job that let the failed batch go would
    /// hold only two and still report five.
    @Test
    func earlierBatchWhoseTransactionFailsAfterTheCommitBodyIsOfferedAgain() async throws {
        // Arrange
        let harness = try await ImportHarness.create()
        let written = try harness.writeExport(sessions: 5)
        let jobs = try harness.jobs(
            interference: ImportInterference(failing: [0]),
            limits: KeyImportLimits(sessionsPerChunk: 3, pieceBytes: ImportHarness.smallLimits(for: written).pieceBytes))

        // Act
        let ticket = harness.submit()
        try await harness.drain(jobs)
        try await harness.drain(jobs)
        let outcome = harness.outcome(of: ticket)
        let held = try await ImportFixture.heldCount(in: harness.store)

        // Assert
        #expect(outcome.map(ImportResult.init) == .imported(sessions: 5, refused: 0))
        #expect(held == 5)
        #expect(harness.merges.all == [3, 2])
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

    /// Limits of two sessions per transaction and pieces of about one session's text (`written`'s bytes over its
    /// sessions, at least 64), so a file of a few sessions crosses several pieces and batches.
    static func smallLimits(for written: WrittenExport) -> KeyImportLimits {
        KeyImportLimits(sessionsPerChunk: 2, pieceBytes: max(64, Int(written.bytes) / max(written.sessions, 1)))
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

    /// Runs a new drain of `jobs` on a manual clock until it is drained or waiting out a failure's backoff, which the
    /// clock never reaches: the next `drain` is the retry.
    func drain(_ jobs: DeferredJobRegistry) async throws {
        _ = try await JobDrain(
            writer: store.writer, readers: store.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource, jitter: .none
        ).drainAvailable()
    }

    /// The import's outcome once it finished; nil while it waits.
    func outcome(of ticket: KeyTransferTicket) -> KeyImportOutcome? {
        switch imports.status(of: ticket) {
        case .finished(let outcome): outcome
        case .waiting, .unknown: nil
        }
    }
}

/// One batch case of `importMergesInTransactionsOfExactlyTheInjectedChunk`: the sessions exported and what each
/// committed transaction of the import must merge.
struct ImportBatchShape: Sendable, CustomTestStringConvertible {
    /// Sessions in the export.
    let sessions: Int
    /// Sessions each committed transaction adds, in order.
    let merges: [Int64]

    /// The case's name in the test report.
    var testDescription: String { "\(sessions) sessions" }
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

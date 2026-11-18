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

/// `e2ee.exportKeys` and `e2ee.importKeys` (EI 1.31, 1.33) do the same work per session and hold the same amounts for
/// ten times the sessions, as exact counts: sessions per chunk, statement steps per page read and per batch merged, the
/// sessions a reader can decode from the file after each chunk, and the import's census meters. The jobs run with small
/// limits, so a few hundred sessions make dozens of chunks. Interop with nio is `KeyExportRoundTripInteropTests`; the
/// import peaks of Fabric-written files at two sizes have their own test (run-17 LK-STREAMING), which these do not repeat.
@Suite(.serialized, .scratchDirectory)
struct KeyTransferWorkTests {
    /// The export's limits: 2 sessions per page.
    private static let exportLimits = KeyExportLimits(sessionsPerChunk: 2)
    /// Sessions per piece of the nio-shaped file and per import transaction; a multiple of three, so a piece is whole
    /// Base64 groups of whole sessions.
    private static let perPiece = 3
    /// The readers' bytes.
    private static let reader = CensusName("e2ee.keyExportReader")
    /// The sessions held.
    private static let held = CensusName("e2ee.importSessions")

    /// Stores holding 6 and 60 sessions export them in pages of 2 and a last, empty page that finishes the file: 3 and
    /// 30 pages of exactly 2 sessions. After every page the file on disk holds every session written but the last one
    /// (whose end the reader's 32-byte trailer hold-back keeps), so the export keeps less than a session of text; after
    /// the last page it holds all of them. Every full page costs the same statement steps in both stores, and so does
    /// the last page: the page query seeks from its cursor whatever the store's size. An export that read every session
    /// in one page, or kept the file's text until the end, fails.
    @Test func exportWritesEveryPageToTheFileAndReadsEachInTheSameStepsAtTenTimesTheSessions() async throws {
        // Arrange
        let sizes = [6, 60]

        // Act
        var runs: [ExportRun] = []
        for size in sizes {
            runs.append(try await Self.export(sessions: size))
        }

        // Assert
        #expect(runs.map(\.outcome) == sizes.map { KeyExportOutcome.exported(sessions: $0, skipped: 0) })
        #expect(runs.map { $0.pages.map(\.written) } == sizes.map { Array(repeating: 2, count: $0 / 2) + [0] })
        #expect(runs.map(\.notReadable) == sizes.map { Array(repeating: 1, count: $0 / 2) + [0] })
        #expect(runs[0].pages.last?.steps == runs[1].pages.last?.steps)
        try #require(runs[0].pages.count > 0)
        #expect(runs.map(\.fullPageSteps) == [[runs[0].pages[0].steps], [runs[0].pages[0].steps]])
        #expect(runs[0].pages[0].steps > 0)
    }

    /// nio writes a key export as one unwrapped, unpadded Base64 line of a JSON array with `, ` between sessions. Files of
    /// 6 and 60 such sessions, read in pieces of exactly 3 sessions' text and merged 3 per transaction, both import
    /// every session, in 2 and 20 transactions of 3. The first transaction (which also interns the room) costs the same
    /// statement steps at both sizes, and every later one costs one same count: merging does not slow as the store
    /// grows. The readers' bytes and the sessions held peak at the same values for both files, at most a piece and a
    /// session of text (the armour keeps the Base64 of the piece that holds the footer until the file's end) and two
    /// transactions' sessions, and both meters end at zero. An import that kept the line until its line break, or more
    /// than its batch of sessions, fails.
    @Test func importOfANioShapedFileHoldsTheSamePeaksAndMergesEveryBatchInTheSameStepsAtTenTimesTheSessions() async throws {
        // Arrange
        let sizes = [6, 60]

        // Act
        var runs: [ImportRun] = []
        for size in sizes {
            runs.append(try await Self.importNioShaped(sessions: size))
        }

        // Assert
        #expect(runs.map(\.result) == sizes.map { ImportResult.imported(sessions: $0, refused: 0) })
        #expect(runs.map(\.held) == sizes.map { Int64($0) })
        #expect(runs.map { $0.transactions.map(\.merged) } == sizes.map { Array(repeating: Self.perPiece, count: $0 / Self.perPiece) })
        #expect(runs[0].transactions.first?.steps == runs[1].transactions.first?.steps)
        #expect(runs[0].reader == runs[1].reader)
        #expect(runs[0].sessions == runs[1].sessions)
        #expect(runs[0].reader.current == 0 && runs[0].reader.imbalances == 0)
        #expect(runs[0].reader.peak > 0 && runs[0].reader.peak <= runs[0].pieceBytes + runs[0].elementBytes)
        #expect(runs[0].sessions.current == 0 && runs[0].sessions.imbalances == 0)
        #expect(runs[0].sessions.peak >= Self.perPiece && runs[0].sessions.peak <= 2 * Self.perPiece)
        try #require(runs[0].transactions.count > 1)
        #expect(runs.map(\.laterSteps) == [[runs[0].transactions[1].steps], [runs[0].transactions[1].steps]])
    }

    /// Plants `count` sessions in a new store and exports them through a drain of the job behind `PageRecordingExportJob`.
    private static func export(sessions count: Int) async throws -> ExportRun {
        let harness = try await ImportHarness.create()
        let decryption = DecryptionService(device: harness.own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
        try await SessionSeeds.plant(
            count, in: try RoomId(ImportFixture.room), store: harness.store, own: harness.own, keys: harness.keys, decryption: decryption)
        let exports = KeyTransfers<KeyExportRequest, KeyExportOutcome>()
        let record = PageRecord(file: harness.file)
        var jobs = DeferredJobRegistry()
        try jobs.register(PageRecordingExportJob(job: ExportKeysJob(exports: exports, rounds: 1_000, limits: exportLimits), record: record))
        let ticket = exports.submit(KeyExportRequest(destination: harness.file, passphrase: Passphrase(ImportHarness.passphrase)))
        _ = try await JobDrain(
            writer: harness.store.writer, readers: harness.store.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource,
            jitter: .none
        ).drainAvailable()
        guard case .finished(let outcome) = exports.status(of: ticket) else {
            throw KeyTransferWorkError.unfinished
        }
        let pages = record.pages
        let readable = try readableSessions(in: harness.file, afterPages: pages.map(\.fileBytes))
        var written = 0
        let notReadable = zip(pages, readable).map { page, readable in
            written += page.written
            return written - readable
        }
        return ExportRun(outcome: outcome, pages: pages, notReadable: notReadable)
    }

    /// How many sessions a reader decodes from the file at `url` as it stood after each page: the finished file is
    /// verified, then decrypted forward to each page's length, and through its end after the last page.
    private static func readableSessions(in url: URL, afterPages lengths: [Int]) throws -> [Int] {
        let text = Array(try Data(contentsOf: url))
        var verifier = KeyExportVerifier(passphrase: Passphrase(ImportHarness.passphrase))
        try verifier.consume(text)
        var decryptor = KeyExportDecryptor(verified: try verifier.finish())
        var readable: [Int] = []
        var start = 0
        var count = 0
        for (page, length) in lengths.enumerated() {
            try #require(
                start <= length && length <= text.count,
                "page \(page + 1) of the export ends at byte \(length), after a page ending at \(start), but the file holds \(text.count) bytes")
            count += try decryptor.decrypt(Array(text[start..<length])).count
            if length == text.count {
                count += try decryptor.finish().count
            }
            start = length
            readable.append(count)
        }
        return readable
    }

    /// Writes a nio-shaped export of `count` sessions claimed by a new store's own device and imports it through a drain
    /// of the job behind `TransactionRecordingImportJob`, reading pieces of `perPiece` sessions' text.
    private static func importNioShaped(sessions count: Int) async throws -> ImportRun {
        let harness = try await ImportHarness.create()
        let file = try NioShapedExport.write(sessions: count, sender: harness.keys, to: harness.file)
        let census = ResourceCensus.standalone()
        let record = TransactionRecord()
        let limits = KeyImportLimits(sessionsPerChunk: perPiece, pieceBytes: 4 * perPiece * file.separatedElementBytes / 3)
        let decryption = DecryptionService(device: harness.own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
        var jobs = DeferredJobRegistry()
        try jobs.register(
            TransactionRecordingImportJob(
                job: ImportKeysJob(imports: harness.imports, decryption: decryption, limits: limits, census: census), record: record))
        let ticket = harness.submit()
        _ = try await JobDrain(
            writer: harness.store.writer, readers: harness.store.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource,
            jitter: .none
        ).drainAvailable()
        guard let outcome = harness.outcome(of: ticket) else {
            throw KeyTransferWorkError.unfinished
        }
        return ImportRun(
            result: ImportResult(outcome), held: try await ImportFixture.heldCount(in: harness.store), transactions: record.transactions,
            reader: census.heldBytes(reader).reading, sessions: census.heldBytes(held).reading, pieceBytes: limits.pieceBytes,
            elementBytes: file.separatedElementBytes - 2)
    }
}

/// What one export did and left readable.
private struct ExportRun {
    /// How it ended.
    let outcome: KeyExportOutcome
    /// Its pages, in order.
    let pages: [ExportPageWork]
    /// After each page, the sessions written so far that a reader cannot decode from the file yet.
    let notReadable: [Int]

    /// The distinct statement steps of the pages that wrote sessions.
    var fullPageSteps: Set<Int64> { Set(pages.filter { $0.written > 0 }.map(\.steps)) }
}

/// One export page: the statement steps of the snapshot that read it, the sessions it wrote and the file's length after it.
private struct ExportPageWork: Sendable, Equatable {
    /// Statement steps of `prepareChunk`.
    let steps: Int64
    /// Sessions written.
    let written: Int
    /// The file's length once the page's chunk committed.
    let fileBytes: Int
}

/// What one import did and held.
private struct ImportRun {
    /// How it ended.
    let result: ImportResult
    /// Sessions the store holds afterwards.
    let held: Int64
    /// Its committed transactions, in order.
    let transactions: [ImportTransactionWork]
    /// The readers' bytes.
    let reader: HeldReading
    /// The sessions held.
    let sessions: HeldReading
    /// The bytes one piece of the file takes.
    let pieceBytes: Int
    /// The length of one session's JSON in the file.
    let elementBytes: Int

    /// The distinct statement steps of the transactions after the first.
    var laterSteps: Set<Int64> { Set(transactions.dropFirst().map(\.steps)) }
}

/// One committed import transaction: the sessions it merged and its statement steps.
private struct ImportTransactionWork: Sendable, Equatable {
    /// Sessions merged.
    let merged: Int
    /// Statement steps of the job's `commit`.
    let steps: Int64
}

/// Why a run could not be measured.
private enum KeyTransferWorkError: Error {
    /// The drain ended with the transfer still waiting.
    case unfinished
}

/// `ExportKeysJob` as the drain runs it, recording each page: the statement steps of the snapshot read that prepared it,
/// the sessions its chunk wrote and the export file's length once that chunk committed. Everything forwards unchanged.
private struct PageRecordingExportJob: DeferredJob {
    /// The real job's name, so the drain treats this job as `e2ee.exportKeys`.
    static let name = ExportKeysJob.name
    /// The real job's policy.
    static let drainPolicy = ExportKeysJob.drainPolicy
    /// The real job's priority.
    static let priority = ExportKeysJob.priority

    /// The job under test.
    let job: ExportKeysJob
    /// The pages so far.
    let record: PageRecord

    /// Forwards and records the snapshot's steps.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<ExportPage> {
        let before = snapshot.statementSteps
        let planning = try job.prepareChunk(snapshot)
        record.prepared(steps: snapshot.statementSteps - before)
        return planning
    }

    /// Forwards and records the sessions written.
    func compute(_ page: ExportPage) async throws(JobFailure) -> Int {
        let written = try await job.compute(page)
        record.computed(written)
        return written
    }

    /// Forwards.
    func commit(_ output: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        try job.commit(output, in: &txn)
    }

    /// Forwards and records the page with the file's length.
    func committed(_ output: Int) {
        job.committed(output)
        record.committed()
    }
}

/// The pages a `PageRecordingExportJob` saw.
private final class PageRecord: Sendable {
    /// The export file.
    private let file: URL
    /// The finished pages and the one in progress.
    private let state = Mutex(PageRecordState())

    /// An empty record of the export into `file`.
    init(file: URL) {
        self.file = file
    }

    /// The steps of the last `prepareChunk`.
    func prepared(steps: Int64) {
        state.withLock { $0.steps = steps }
    }

    /// The sessions the chunk wrote.
    func computed(_ written: Int) {
        state.withLock { $0.written = written }
    }

    /// The chunk committed: the page is finished, with the length of the file being written now.
    func committed() {
        let length = Self.size(of: KeyFileWriter.partialFile(of: file)) ?? Self.size(of: file) ?? -1
        state.withLock { state in
            state.pages.append(ExportPageWork(steps: state.steps, written: state.written, fileBytes: length))
        }
    }

    /// Every finished page, in order.
    var pages: [ExportPageWork] { state.withLock(\.pages) }

    /// The size of the file at `url`, nil when there is none: the export writes its hidden file until the last page
    /// closes it into the destination's place.
    static func size(of url: URL) -> Int? {
        try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int
    }
}

/// What a `PageRecord` holds.
private struct PageRecordState: Sendable {
    /// Finished pages.
    var pages: [ExportPageWork] = []
    /// The steps of the page in progress.
    var steps: Int64 = 0
    /// The sessions of the page in progress.
    var written = 0
}

/// `ImportKeysJob` as the drain runs it, recording the sessions each committed transaction merged and the statement
/// steps of the real job's `commit` in it. Everything forwards unchanged.
private struct TransactionRecordingImportJob: DeferredJob {
    /// The real job's name, so the drain treats this job as `e2ee.importKeys`.
    static let name = ImportKeysJob.name
    /// The real job's policy.
    static let drainPolicy = ImportKeysJob.drainPolicy
    /// The real job's priority.
    static let priority = ImportKeysJob.priority

    /// The job under test.
    let job: ImportKeysJob
    /// The committed transactions so far.
    let record: TransactionRecord

    /// Forwards.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<KeyImportPlan> {
        try job.prepareChunk(snapshot)
    }

    /// Forwards.
    func compute(_ plan: KeyImportPlan) async throws(JobFailure) -> KeyImportChunk {
        try await job.compute(plan)
    }

    /// Forwards and keeps the transaction's work until it commits.
    func commit(_ output: KeyImportChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let before = txn.statementSteps
        let outcome = try job.commit(output, in: &txn)
        let merged =
            switch outcome {
            case .progressed(let processed): processed
            case .discardedStale, .drained: 0
            }
        record.stage(ImportTransactionWork(merged: merged, steps: txn.statementSteps - before))
        return outcome
    }

    /// Records the committed transaction and forwards.
    func committed(_ output: KeyImportChunk) {
        record.confirm()
        job.committed(output)
    }
}

/// The transactions a `TransactionRecordingImportJob` saw commit.
private final class TransactionRecord: Sendable {
    /// Committed transactions and the one running.
    private let state = Mutex(TransactionRecordState())

    /// An empty record.
    init() {}

    /// Keeps the running transaction's work until it commits.
    func stage(_ work: ImportTransactionWork) {
        state.withLock { $0.running = work }
    }

    /// The running transaction committed.
    func confirm() {
        state.withLock { state in
            if let running = state.running {
                state.committed.append(running)
            }
            state.running = nil
        }
    }

    /// Every committed transaction, in order.
    var transactions: [ImportTransactionWork] { state.withLock(\.committed) }
}

/// What a `TransactionRecord` holds.
private struct TransactionRecordState: Sendable {
    /// Committed transactions.
    var committed: [ImportTransactionWork] = []
    /// The running transaction, until it commits.
    var running: ImportTransactionWork?
}

/// A key export laid out as matrix-nio's exporter writes it (`Olm.export_keys_static`): the JSON array of `json.dumps`
/// (`, ` and `: ` separators, nio's member order), encrypted per the spec with `ImportHarness.passphrase` and 1,000
/// PBKDF2 rounds, and armoured as one unpadded Base64 line between the header and the footer, which ends the file
/// without a line break. Every session is new, in `ImportFixture.room`, claimed by the same device, so every element
/// has the same length.
private struct NioShapedExport {
    /// The bytes one element takes in the plaintext with its `, ` separator.
    let separatedElementBytes: Int

    /// Writes the export of `count` sessions claimed by `sender` to `url`.
    static func write(sessions count: Int, sender: DeviceKeyPair, to url: URL) throws -> NioShapedExport {
        let elements = try (0..<count).map { _ in try element(sender: sender) }
        guard let length = elements.first?.count, elements.allSatisfy({ $0.count == length }) else {
            throw NioShapedExportError.unequalElements
        }
        let plaintext = Array("[".utf8) + Array(elements.joined(separator: Array(", ".utf8))) + Array("]".utf8)
        var generator = SystemRandomNumberGenerator()
        let salt = RandomBytes.bytes(count: 16, using: &generator)
        let iv = try AESBlock(RandomBytes.bytes(count: 16, using: &generator).enumerated().map { $0.offset == 8 ? $0.element & 0x7F : $0.element })
        let derived = try PBKDF2.sha512(
            password: SecretBytes(Array(ImportHarness.passphrase.utf8)), salt: salt, rounds: try PBKDF2Rounds(1_000), length: 64)
        let keys = derived.withSecretBytes { (aes: SecretBytes(Array($0.prefix(32))), mac: SecretBytes(Array($0.dropFirst(32)))) }
        let rounds = (0..<4).reversed().map { UInt8(truncatingIfNeeded: 1_000 >> (8 * $0)) }
        let payload: [UInt8] = [1] + salt + iv.bytes + rounds + (try AESCTR.apply(key: try AES256Key(keys.aes), iv: iv, to: plaintext))
        let armoured = Base64.encode(payload + HMACSHA256.tag(key: keys.mac, message: payload))
        let text = "-----BEGIN MEGOLM SESSION DATA-----\n\(armoured)\n-----END MEGOLM SESSION DATA-----"
        try Data(text.utf8).write(to: url)
        return NioShapedExport(separatedElementBytes: length + 2)
    }

    /// One new session claimed by `sender`, as `json.dumps` writes nio's export object.
    private static func element(sender: DeviceKeyPair) throws -> [UInt8] {
        let state = Megolm.inbound(fromOutbound: try Megolm.newOutbound())
        let key = try Megolm.export(state, at: state.firstKnownIndex).base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
        let members = [
            #""algorithm": "m.megolm.v1.aes-sha2""#, #""sender_key": "\#(sender.curve25519.base64)""#,
            #""sender_claimed_keys": {"ed25519": "\#(sender.ed25519.base64)"}"#, #""forwarding_curve25519_key_chain": []"#,
            #""room_id": "\#(ImportFixture.room)""#, #""session_id": "\#(state.sessionId.value)""#, #""session_key": "\#(key)""#,
        ]
        return Array("{\(members.joined(separator: ", "))}".utf8)
    }
}

/// Why a nio-shaped export could not be written.
private enum NioShapedExportError: Error {
    /// The sessions' elements differ in length, so pieces would not hold whole sessions.
    case unequalElements
}

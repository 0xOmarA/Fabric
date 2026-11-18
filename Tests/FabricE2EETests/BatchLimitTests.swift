import FabricAPI
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// The chunk sizes of the E2EE jobs (EI 1.11, 1.20, 1.27, 1.30, 1.31, 1.33; backbone 2.3): each is an injected limit whose
/// default is the production value, so tests lower it while the production composition, which passes nothing, keeps
/// the documented numbers. Every expectation is an exact count.
@Suite(.scratchDirectory)
struct BatchLimitTests {
    /// A key import built without limits merges 500 sessions per transaction and reads the file 256 KiB at a time.
    @Test func keyImportDefaultsToFiveHundredSessionsAndQuarterMebibytePieces() {
        // Arrange
        let parts = Self.parts()

        // Act
        let job = ImportKeysJob(imports: KeyTransfers(), decryption: parts.decryption)

        // Assert
        #expect(job.limits == KeyImportLimits(sessionsPerChunk: 500, pieceBytes: 262_144))
        #expect(KeyImportLimits.standard == job.limits)
    }

    /// A key export built without limits writes 500 sessions per chunk.
    @Test func keyExportDefaultsToFiveHundredSessionsPerChunk() {
        // Arrange
        let exports = KeyTransfers<KeyExportRequest, KeyExportOutcome>()

        // Act
        let job = ExportKeysJob(exports: exports, rounds: 1)

        // Assert
        #expect(job.limits == KeyExportLimits(sessionsPerChunk: 500))
        #expect(KeyExportLimits.standard == job.limits)
    }

    /// A key export built as the production composition builds it, without a round count, derives each file's keys with
    /// the spec's 500,000 PBKDF2 rounds (third test audit B3): fewer would make a leaked file's passphrase cheap to guess.
    @Test func keyExportDefaultsToFiveHundredThousandRounds() {
        // Arrange
        let exports = KeyTransfers<KeyExportRequest, KeyExportOutcome>()

        // Act
        let job = ExportKeysJob(exports: exports)

        // Assert
        #expect(job.rounds == 500_000)
    }

    /// A backup restore built without limits merges 250 copies per transaction, and a history share's restore built
    /// without limits merges exactly as many per step as that restore (EI 1.27, 1.30): `restoreLimits` reads the limits
    /// the share's restore itself merges by, so a share that handed its restore another count fails here.
    @Test func backupRestoreDefaultsToTwoHundredFiftyCopiesAndAHistoryShareMergesAsMany() async throws {
        // Arrange
        let parts = Self.parts()
        let readers = try await Self.readers()

        // Act
        let restore = BackupRestoreJob(device: parts.device, sender: RefusingSender(), decryption: parts.decryption, creator: parts.creator)
        let share = ShareHistoryKind(
            device: parts.device, sender: RefusingSender(), facts: NoRoomFacts(), staging: AccountFolder(["staging"], in: try TestScratch.newFolder(named: "account")),
            readers: readers, decryption: parts.decryption, creator: parts.creator)

        // Assert
        #expect(restore.limits == BackupRestoreLimits(sessionsPerCommit: 250))
        #expect(BackupRestoreLimits.standard == restore.limits)
        #expect(share.restoreLimits == restore.limits)
        #expect(share.restoreLimits == BackupRestoreLimits.standard)
    }

    /// The re-decryption job built without limits decrypts 100 waiting events per chunk and reads 100 marked sessions,
    /// and a decryption service built without an inline limit decrypts 200 waiting events inline per transaction.
    @Test func redecryptionDefaultsToOneHundredPerChunkAndInlineDecryptionToTwoHundredEvents() {
        // Arrange
        let parts = Self.parts()

        // Act
        let job = RedecryptJob(decryption: parts.decryption)

        // Assert
        #expect(job.limits == RedecryptLimits(eventsPerChunk: 100, sessionsPerChunk: 100))
        #expect(RedecryptLimits.standard == job.limits)
        #expect(parts.decryption.inlineBudget == DecryptionBudget(inlineEvents: 200))
        #expect(DecryptionBudget.standard == parts.decryption.inlineBudget)
    }

    /// A backup upload built without limits sends and records 100 sessions per chunk, and a chunk size below one is
    /// raised to one, so a lowered upload still makes progress.
    @Test func backupUploadDefaultsToOneHundredSessionsPerChunk() {
        // Arrange
        let parts = Self.parts()

        // Act
        let job = BackupUploadJob(device: parts.device, sender: RefusingSender(), creator: parts.creator)
        let lowered = [0, -3].map { BackupUploadLimits(sessionsPerChunk: $0).sessionsPerChunk }

        // Assert
        #expect(job.limits == BackupUploadLimits(sessionsPerChunk: 100))
        #expect(BackupUploadLimits.standard == job.limits)
        #expect(lowered == [1, 1])
    }

    /// A limit below one is raised to one, so a chunk built from a lowered limit always makes progress.
    @Test func limitsBelowOneAreRaisedToOne() {
        // Arrange
        let counts = [0, -3]

        // Act
        let lowered = counts.map { count in
            [
                KeyImportLimits(sessionsPerChunk: count, pieceBytes: count).sessionsPerChunk,
                KeyImportLimits(sessionsPerChunk: count, pieceBytes: count).pieceBytes,
                KeyExportLimits(sessionsPerChunk: count).sessionsPerChunk,
                BackupRestoreLimits(sessionsPerCommit: count).sessionsPerCommit,
                RedecryptLimits(eventsPerChunk: count, sessionsPerChunk: count).eventsPerChunk,
                RedecryptLimits(eventsPerChunk: count, sessionsPerChunk: count).sessionsPerChunk,
                DecryptionBudget(inlineEvents: count).inlineEvents,
            ]
        }

        // Assert
        #expect(lowered == [Array(repeating: 1, count: 7), Array(repeating: 1, count: 7)])
    }

    /// The salvage of retired stores built without a chunk merges 500 sessions per transaction (EI 1.11), the size every
    /// composition root's `RuntimeEnvironment.salvageChunk` passes on.
    @Test func retiredSalvageDefaultsToFiveHundredSessionsPerTransaction() {
        // Arrange
        let parts = Self.parts()

        // Act
        let job = SalvageRetiredJob(own: parts.device, sources: NoRetiredSources(), decryption: parts.decryption, creator: parts.creator)

        // Assert
        #expect(job.chunk == SalvageChunkSize(sessions: 500))
        #expect(SalvageChunkSize.standard == job.chunk)
    }

    /// A salvage chunk below one session is raised to one, so every chunk moves the source's cursor; one and more are
    /// kept as given.
    @Test func retiredSalvageChunkBelowOneSessionIsRaisedToOne() {
        // Arrange
        let counts = [0, -3, 1, 2]

        // Act
        let chunks = counts.map { SalvageChunkSize(sessions: $0).sessions }

        // Assert
        #expect(chunks == [1, 1, 1, 2])
    }

    /// The device, intent creator and decryption service the jobs are built over.
    private static func parts() -> JobParts {
        let device = OwnDevice(
            user: try! UserId("@alice:fabric.test"), device: try! DeviceId("LIMITDEVICE"),
            account: try! AccountKey("00112233445566778899aabbccddeeff"))
        let creator = IntentCreator(kinds: IntentKindRegistry())
        return JobParts(
            device: device, creator: creator, decryption: DecryptionService(device: device, creator: creator, sources: .detached))
    }

    /// A reader pool over a new, empty account store.
    private static func readers() async throws -> ReaderPool {
        let store = StoreLocation(
            root: FabricPaths(root: try TestScratch.newFolder(named: "store")), account: try AccountKey("00112233445566778899aabbccddeeff"))
        _ = try await StoreTemplates.createAccountStore(store, modules: try SchemaModuleSet.accountStore([DataCoreModule.self]), creator: .app)
        return try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: NoSealingKey())
    }
}

/// What the jobs under test are built over.
private struct JobParts {
    /// This device.
    let device: OwnDevice
    /// An intent creator over an empty registry.
    let creator: IntentCreator
    /// A decryption service with the default budget.
    let decryption: DecryptionService
}

/// A coordinator that refuses every request: the jobs under test are only built, never run.
private struct RefusingSender: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .localFault(.unclassifiedTransportOutcome)
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .localFault(.unclassifiedTransportOutcome)
    }
}

/// Room facts that know nothing: the kind under test is only built, never run.
private struct NoRoomFacts: RoomFactsSource {
    /// Unknown.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact { .unknown }
    /// Unknown.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact { .unknown }
    /// Unknown.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        .unknown(.notYetLoaded)
    }
    /// Unknown.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        .unknown(.notYetLoaded)
    }
    /// Unknown.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        .unknown(.notYetLoaded)
    }

    /// No refresh: these fixed facts never leave a room waiting for one.
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        nil
    }
}

/// A sealing key that is never available: the reader pool under test is opened, never read from.
private struct NoSealingKey: SealingKeyProvider {
    /// Locked.
    func currentSealingKey() -> SealingKeyRead {
        .unavailable(.locked)
    }
}

/// No retired store: the salvage job is only built, never drained.
private struct NoRetiredSources: RetiredSalvageSources {
    /// None.
    var sources: [SalvageSource] { [] }

    /// Never asked: there is no source.
    func open(_ source: SalvageSource) async -> SalvageSourceOpening {
        .unreadable
    }

    /// Never asked: there is no source.
    func previousOwnerMayCommit(_ source: SalvageSource) async -> Bool {
        false
    }
}

import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// `edge.profilePhoto` run by the intent engine on a manual clock (ES 3.2; R094, R163): the staged picture is uploaded
/// unencrypted to the URI `create` returned and that URI becomes `avatar_url`; the server's profile-field policy and its
/// `m.upload.size` are checked before any request; a kill after the upload resumes the `avatar_url` write with the same
/// URI and never uploads twice; and the staged copy is deleted when the intent ends.
@Suite(.scratchDirectory)
struct ProfilePhotoKindTests {
    /// The picture's bytes.
    static let picture: [UInt8] = Array("not really a jpeg, the server stores bytes".utf8)
    /// The URI `create` returns.
    static let created = "mxc://example.org/createdPhoto"

    /// `create`, then the bytes to the created URI, then `avatar_url` set to that URI; the intent is gone and so is the
    /// staged copy.
    @Test func profilePhotoUploadsThenSetsAvatarUrl() async throws {
        // Arrange
        let fixture = try await PhotoFixture.make()
        fixture.sender.script(.createContent, .value(CreateContentResponse(contentUri: try MxcUri(Self.created))))
        fixture.sender.script(.setProfileField, .value(JSONObject()))
        let id = try await fixture.insert(Self.picture)

        // Act
        let engine = fixture.engine()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        let header = try await fixture.header(of: id)

        // Assert
        #expect(fixture.sender.requests.map(\.operation) == [.createContent, .setProfileField])
        #expect(fixture.transfers.uploads == [PhotoUpload(target: .created(Self.created), bytes: Self.picture)])
        #expect(try fixture.sender.requests(.setProfileField).map { try JSONDocument.parse($0.body ?? []).root.decode(String.self, at: "avatar_url") } == [Self.created])
        #expect(header == nil)
        #expect(fixture.staging.names().isEmpty)
    }

    /// A server without `create` (`M_UNRECOGNIZED`) gets a plain upload, whose URI becomes `avatar_url`.
    @Test func serverWithoutCreateGetsAPlainUpload() async throws {
        // Arrange
        let fixture = try await PhotoFixture.make()
        fixture.sender.script(.createContent, .failure(.rejected(.unrecognized, status: 404)))
        fixture.sender.script(.setProfileField, .value(JSONObject()))
        let id = try await fixture.insert(Self.picture)

        // Act
        let engine = fixture.engine()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        let header = try await fixture.header(of: id)

        // Assert
        #expect(fixture.transfers.uploads == [PhotoUpload(target: .direct, bytes: Self.picture)])
        #expect(try fixture.sender.requests(.setProfileField).map { try JSONDocument.parse($0.body ?? []).root.decode(String.self, at: "avatar_url") } == [RecordingTransfers.allocated])
        #expect(header == nil)
    }

    /// `m.profile_fields` disallowing `avatar_url`: the intent fails `notPermittedByServer` with no request and no
    /// upload, and the staged copy is deleted.
    @Test func photoOfAServerManagedAvatarSendsNothing() async throws {
        // Arrange
        let managed = ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["avatar_url"]))
        let fixture = try await PhotoFixture.make(facts: FixedServerFacts(ServerFactsExamples.policy(capabilities: managed)))
        let id = try await fixture.insert(Self.picture)

        // Act
        let engine = fixture.engine()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        let header = try await fixture.header(of: id)

        // Assert
        #expect(header?.state == .failed)
        #expect(header?.terminalReason == .known(.notPermittedByServer))
        #expect(fixture.sender.requests.isEmpty)
        #expect(fixture.transfers.uploads.isEmpty)
        #expect(fixture.staging.names().isEmpty)
    }

    /// A picture one byte over the stored `m.upload.size` fails `M_TOO_LARGE` before any request; one of exactly that
    /// size is uploaded.
    @Test func oversizedPhotoIsRefusedBeforeAnyRequest() async throws {
        // Arrange
        let over = try await PhotoFixture.make(limit: .bytes(Int64(Self.picture.count - 1)))
        let exact = try await PhotoFixture.make(limit: .bytes(Int64(Self.picture.count)))
        exact.sender.script(.createContent, .value(CreateContentResponse(contentUri: try MxcUri(Self.created))))
        exact.sender.script(.setProfileField, .value(JSONObject()))
        let refused = try await over.insert(Self.picture)
        _ = try await exact.insert(Self.picture)

        // Act
        let overEngine = over.engine()
        _ = try await overEngine.runUntilQuiescent()
        await overEngine.stop()
        let exactEngine = exact.engine()
        _ = try await exactEngine.runUntilQuiescent()
        await exactEngine.stop()
        let header = try await over.header(of: refused)

        // Assert
        #expect(header?.terminalReason == .known(ProfilePhotoKind.tooLarge))
        #expect(ProfilePhotoKind.tooLarge == .rejected(try ErrorCode("M_TOO_LARGE")))
        #expect(over.sender.requests.isEmpty)
        #expect(over.transfers.uploads.isEmpty)
        #expect(exact.transfers.uploads.count == 1)
    }

    /// The recording of a refusal whose commit is refused (every commit of the first engine fails) leaves the intent
    /// at `prepare` with its staged picture, so a later run that the server lets through still has the bytes to upload;
    /// the picture goes only once the failure's own transaction committed (C-17).
    @Test func aRefusedCommitOfTheRecordingKeepsThePicture() async throws {
        // Arrange
        let fixture = try await PhotoFixture.make(limit: .bytes(Int64(Self.picture.count - 1)))
        let id = try await fixture.insert(Self.picture)
        let rule = CrashScopeRule(name: "store.beforeCommit", match: .every, action: .fail)
        let first = fixture.engine()
        try await CrashPoints.withRules([rule], world: fixture.root) { _ async throws in
            _ = try await first.runUntilQuiescent()
            await first.stop()
        }
        let between = (header: try await fixture.header(of: id), names: fixture.staging.names())

        // Act
        let next = fixture.engine()
        _ = try await next.runUntilQuiescent()
        await next.stop()
        let header = try await fixture.header(of: id)

        // Assert
        #expect(between.header?.step == ProfilePhotoStep.prepare.rawValue)
        #expect(between.header?.state != .failed)
        #expect(between.names == [id.description])
        #expect(header?.terminalReason == .known(ProfilePhotoKind.tooLarge))
        #expect(fixture.staging.names().isEmpty)
    }

    /// The process dies after the upload was recorded and before `avatar_url` was written (`profilePhoto.afterUpload`,
    /// armed to fail in the first process): the next process's engine resumes from the committed payload, sets
    /// `avatar_url` to the same created URI, and the picture was uploaded exactly once.
    @Test func killBetweenUploadAndSetFinishesWithOneUpload() async throws {
        // Arrange
        let fixture = try await PhotoFixture.make()
        fixture.sender.script(.createContent, .value(CreateContentResponse(contentUri: try MxcUri(Self.created))))
        fixture.sender.script(.setProfileField, .value(JSONObject()))
        let id = try await fixture.insert(Self.picture)
        let rule = CrashScopeRule(name: ProfilePhotoKind.afterUpload.name, match: .every, action: .fail)
        let first = fixture.engine()
        try await CrashPoints.withRules([rule], world: fixture.root) { _ async throws in
            _ = try await first.runUntilQuiescent()
            await first.stop()
        }
        let between = try await fixture.header(of: id)
        let setsBefore = fixture.sender.requests(.setProfileField).count

        // Act
        let next = fixture.engine()
        _ = try await next.runUntilQuiescent()
        if let deadline = fixture.time.nextDeadline {
            await fixture.time.advance(by: deadline.after)
        }
        await next.stop()
        let header = try await fixture.header(of: id)

        // Assert
        #expect(between?.step == ProfilePhotoStep.setAvatar.rawValue)
        #expect(setsBefore == 0)
        #expect(fixture.transfers.uploads.count == 1)
        #expect(try fixture.sender.requests(.setProfileField).map { try JSONDocument.parse($0.body ?? []).root.decode(String.self, at: "avatar_url") } == [Self.created])
        #expect(header == nil)
    }

    /// The payload survives its row: each upload state reads back as itself.
    @Test func payloadRoundTripsThroughItsStoredForm() throws {
        // Arrange
        let photo = StagedPhoto(name: "0011", byteCount: 42, contentType: "image/jpeg")
        let payloads = [
            ProfilePhotoPayload(photo), ProfilePhotoPayload(photo: photo, upload: .created(try MxcUri(Self.created))),
            ProfilePhotoPayload(photo: photo, upload: .direct), ProfilePhotoPayload(photo: photo, upload: .uploaded(try MxcUri(Self.created))),
        ]

        // Act
        let decoded = try payloads.map { try ProfilePhotoPayload(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(decoded == payloads)
    }

    /// Settings stages a picture outside the owner, after reads it awaits, so a logout's wipe can retire the account
    /// directory first (EI 1.11): the picture is not written, and neither the account directory nor its staging folders
    /// come back, so no copy of the user's picture outlives the logout and the other process's wipe lease never meets a
    /// directory without its store (backbone 3.1, CR-W13-71).
    @Test func stagingAfterTheWipeRetiredTheAccountDirectoryWritesNothing() throws {
        // Arrange
        let root = FabricPaths(root: try TestScratch.newFolder(named: "photo"))
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let paths = root.account(account)
        try FileManager.default.createDirectory(at: paths.spill, withIntermediateDirectories: true)
        let tombstone = root.accounts.appending(path: ".wipe-" + account.rawValue, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: paths.directory, to: tombstone)
        let staging = ProfilePhotoStaging(staging: paths.stagingFolder)

        // Act
        let result = Result { () throws(PhotoStagingFailure) in try staging.stage(Self.picture, named: "0011", contentType: "image/jpeg") }

        // Assert
        #expect(throws: PhotoStagingFailure.notWritten) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: paths.directory.path(percentEncoded: false)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: tombstone.appending(path: "staging").path(percentEncoded: false)) == ["spill"])
    }
}

/// One account's store, the intent engine on a manual clock, a scripted server and recorded uploads, for the photo
/// kind.
struct PhotoFixture {
    /// The scripted server.
    let sender: ScriptedSender
    /// The recorded uploads.
    let transfers: RecordingTransfers
    /// The store's writer.
    let writer: FencedWriter
    /// The store's readers.
    let readers: ReaderPool
    /// The store's feed.
    let feed: ChangeFeed
    /// The account's photo staging folder.
    let staging: ProfilePhotoStaging
    /// The manual clocks.
    let time: ManualTimeSource
    /// The data root, the crash world.
    let root: URL
    /// The kinds.
    let kinds: IntentKindRegistry

    /// A fresh store of an account whose stored facts are `facts` and stored upload limit `limit`.
    static func make(facts: any StoredServerFactsSource = FixedServerFacts.legacyServer, limit: UploadSizeLimit = .unknown) async throws -> PhotoFixture {
        let root = try TestScratch.newFolder(named: "photo")
        let paths = FabricPaths(root: root)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = StoreLocation(root: paths, account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self, AccountModule.self])
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: FixedKey(), feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: FixedKey())
        let sender = ScriptedSender()
        let transfers = RecordingTransfers()
        let staging = ProfilePhotoStaging(staging: paths.account(account).stagingFolder)
        var kinds = IntentKindRegistry()
        try kinds.register(
            ProfilePhotoKind(
                context: ProfilePhotoContext(
                    sender: sender, transfers: transfers, account: account, user: try UserId("@alice:example.org"), staging: staging, facts: facts,
                    limit: FixedUploadLimit(limit: limit))))
        return PhotoFixture(
            sender: sender, transfers: transfers, writer: writer, readers: readers, feed: feed, staging: staging, time: ManualTimeSource(), root: root,
            kinds: kinds)
    }

    /// Stages `bytes` and writes the photo intent that names them, as Settings does.
    func insert(_ bytes: [UInt8]) async throws -> IntentID {
        let id = IntentID.random()
        let photo = try staging.stage(bytes, named: id.description, contentType: "image/jpeg")
        let intent = NewIntent<ProfilePhotoKind>(
            id: id, payload: ProfilePhotoPayload(photo), key: IdempotencyKey(kind: ProfilePhotoKind.id, natural: id.bytes), source: .command(.ui),
            dependencies: [], trace: TraceID.random())
        let creator = IntentCreator(kinds: kinds)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            _ = try creator.insert(intent, in: &txn)
        }
        return id
    }

    /// An engine over the store, as a new process's owner starts one.
    func engine() -> IntentEngine {
        IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: OnlineConditions(), time: time.timeSource, jitter: .none)
    }

    /// The intent's row; none once it succeeded.
    func header(of id: IntentID) async throws -> IntentHeader? {
        let lookup = try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: id, in: snapshot) }.value
        switch lookup {
        case .found(let header): return header
        case .noRow: return nil
        }
    }

    /// The commit context of the fixture's own writes, on the manual clock.
    private var context: CommitContext {
        let now = time.timeSource.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// The network is up and the credentials never change.
struct OnlineConditions: WorkConditions {
    /// A satisfied path.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: .satisfied, credentials: CredentialEpoch(1))
    }

    /// No changes.
    func events() -> TrackedStream<WorkConditionEvent> {
        .ended()
    }
}

/// A stored upload limit that never changes.
struct FixedUploadLimit: StoredUploadLimitSource {
    /// The limit.
    let limit: UploadSizeLimit

    /// The limit.
    func storedUploadLimit() async -> UploadSizeLimit {
        limit
    }
}

/// One upload as the server received it.
struct PhotoUpload: Sendable, Equatable {
    /// Where it went.
    let target: PhotoUploadTarget
    /// The bytes the staged file held.
    let bytes: [UInt8]
}

/// Where an upload went.
enum PhotoUploadTarget: Sendable, Equatable {
    /// To this created URI.
    case created(String)
    /// To a URI the server allocated.
    case direct
}

/// Uploads that succeed at once and remember what they carried; a plain upload gets `allocated`.
final class RecordingTransfers: TransferSender {
    /// The URI a plain upload is given.
    static let allocated = "mxc://example.org/allocatedPhoto"
    /// The uploads so far.
    private let log = Mutex<[PhotoUpload]>([])

    /// The uploads so far.
    var uploads: [PhotoUpload] {
        log.withLock { $0 }
    }

    /// Reads the staged file and answers with its URI.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        let file: StagedFile
        let target: PhotoUploadTarget
        let uri: String
        switch request.operation {
        case .toCreated(let endpoint):
            file = endpoint.file
            uri = "mxc://\(endpoint.serverName.rawValue)/\(endpoint.mediaId)"
            target = .created(uri)
        case .direct(let endpoint):
            file = endpoint.file
            uri = Self.allocated
            target = .direct
        }
        guard let data = FileManager.default.contents(atPath: file.url.path(percentEncoded: false)), let mxc = try? MxcUri(uri) else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        log.withLock { $0.append(PhotoUpload(target: target, bytes: [UInt8](data))) }
        return UploadReceipt(uri: mxc, serverDate: .unknown(.notReportedByServer))
    }

    /// Never asked.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        throw .localFault(.unclassifiedTransportOutcome)
    }
}

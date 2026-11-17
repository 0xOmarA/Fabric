import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// `sync.setRoomPhoto` and the photo's removal through the send pipeline's production kinds (R055, R184;
/// `m.room.avatar.yaml`, `content_repo.md`): the staged image goes up as plaintext to a reserved media ID, then
/// `m.room.avatar` is written with that `url` and the image's `info`; an encrypted room changes nothing about it, a kill
/// after the upload writes the state once with the same `url`, the server's upload limit and expired media IDs hold as
/// for attachments, a queued photo's staged image outlives the staged-media sweep while an ended photo's does not, and a
/// removal is a state write of empty content without an upload. Every run stops at a commit
/// (`SendHarness.runEngine(on:until:)`) or where the engine stops by itself, on a clock nothing moves.
@Suite(.scratchDirectory)
struct RoomPhotoSendTests {
    /// The image's plaintext.
    static let image = Data("a room photo".utf8)

    /// The image is reserved a media ID, its plaintext uploaded there, and `m.room.avatar` written with that `url` and
    /// `info` of the image's type, size and pixel size.
    @Test func roomPhotoUploadsThenWritesRoomAvatarWithTheReturnedUrl() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let command = try Self.photo(into: harness)

        // Act
        try await harness.submit(command, lane: .serial(.room(SendHarness.room)))
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.photoSettled)
        let created = harness.server.createdMedia
        let uploads = harness.server.uploads

        // Assert
        #expect(created.count == 1)
        #expect(uploads.map(\.uri) == created)
        #expect(uploads.map(\.method) == [.toCreated])
        #expect(uploads.map(\.bytes) == [Array(Self.image)])
        #expect(harness.server.stateWrites.map(\.eventType) == ["m.room.avatar"])
        #expect(harness.server.stateWrites.map(\.stateKey) == [""])
        #expect(harness.server.stateWrites.first?.json == Self.avatar(url: created.first, size: Self.image.count))
    }

    /// In an encrypted room the image still goes up as its plaintext, never as the staged ciphertext: room state is not
    /// encrypted, so an encrypted file there would be unreadable to every member.
    @Test func roomPhotoInAnEncryptedRoomUploadsPlaintextNotAnEncryptedFile() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = try RoomId("!encrypted:example.org")
        try await harness.join(
            room,
            state: try UnreadFixture.baseState(of: room) + [
                try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption", in: room)
            ])
        let staged = try SendLimitFailureTests.stage(Self.image, into: harness.staging)
        let command = SetRoomPhotoCommand(room: room, image: staged, dimensions: .pixels(width: 64, height: 48))

        // Act
        try await harness.submit(command, lane: .serial(.room(room)))
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.photoSettled)
        let ciphertext = try Data(contentsOf: staged.url(in: harness.staging))

        // Assert
        #expect(harness.server.uploads.map(\.bytes) == [Array(Self.image)])
        #expect(harness.server.uploads.first?.bytes != Array(ciphertext))
        #expect(harness.server.stateWrites.first?.json == Self.avatar(url: harness.server.createdMedia.first, size: Self.image.count))
    }

    /// The owner is killed after the server stored the image and before the upload's recording committed: the next owner
    /// uploads to the same reserved ID again and writes `m.room.avatar` exactly once, with that `url`.
    @Test func roomPhotoKilledAfterUploadWritesStateOnceWithTheSameUrl() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.submit(try Self.photo(into: harness), lane: .serial(.room(SendHarness.room)))
        let rule = CrashScopeRule(name: "photo.afterUploadBeforeRecord", match: .occurrence(1), action: .fail)
        let killed = await CrashPoints.withRules([rule], world: try TestScratch.newFolder(named: "world")) { _ in
            await harness.runEngineUntilItStops(on: ManualTimeSource().timeSource)
        }
        let writesBeforeRestart = harness.server.stateWrites.count

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.photoSettled)
        let created = harness.server.createdMedia

        // Assert
        #expect((try? killed.get()) == nil)
        #expect(writesBeforeRestart == 0)
        #expect(created.count == 1)
        #expect(harness.server.uploads.map { Optional($0.uri) } == [created.first, created.first])
        #expect(harness.server.stateWrites.count == 1)
        #expect(harness.server.stateWrites.first?.json == Self.avatar(url: created.first, size: Self.image.count))
    }

    /// Removing the photo is `m.room.avatar` with content exactly `{}`: no media ID, no upload.
    @Test func removingTheRoomPhotoWritesAvatarWithoutUrl() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let removal = SetStateCommand(room: SendHarness.room, eventType: try EventType("m.room.avatar"), stateKey: StateKey(""), content: JSONObject())

        // Act
        try await harness.submit(removal)
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.photoSettled)

        // Assert
        #expect(harness.server.stateWrites.map(\.eventType) == ["m.room.avatar"])
        #expect(harness.server.stateWrites.map(\.content) == [Array("{}".utf8)])
        #expect(harness.server.createdMedia.isEmpty)
        #expect(harness.server.uploads.isEmpty)
    }

    /// An image larger than the server's `m.upload.size` is refused before any request: no media ID, no upload, no state
    /// write, and the photo leaves the room's lane.
    @Test func roomPhotoOverTheServersLimitSendsNothing() async throws {
        // Arrange
        let harness = try await SendHarness.make(uploadLimit: StatedUploadLimit(bytes: Int64(Self.image.count) - 1))
        try await harness.submit(try Self.photo(into: harness), lane: .serial(.room(SendHarness.room)))

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.photoSettled)
        let intents = try await harness.intents()

        // Assert
        #expect(harness.server.createdMedia.isEmpty)
        #expect(harness.server.uploads.isEmpty)
        #expect(harness.server.stateWrites.isEmpty)
        #expect(intents.isEmpty)
    }

    /// The photo's media ID expired on its upload (`404 M_NOT_FOUND`): it is reserved again once and the state names the
    /// second ID.
    @Test func expiredRoomPhotoIdIsReplacedOnce() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.expireUploads(of: .original, count: 1)
        try await harness.submit(try Self.photo(into: harness), lane: .serial(.room(SendHarness.room)))

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.photoSettled)
        let created = harness.server.createdMedia

        // Assert
        #expect(created.count == 2)
        #expect(harness.server.uploads.map(\.expired) == [true, false])
        #expect(harness.server.stateWrites.first?.json == Self.avatar(url: created.last, size: Self.image.count))
    }

    /// The staged-media sweep keeps the image of a photo still queued, which nothing else refers to before its upload's
    /// recording creates the hold, and deletes the images of a photo refused for good (its intent left the store), a
    /// succeeded one and a cancelled one.
    @Test func sweepKeepsAQueuedPhotosImageAndDeletesTheImagesOfEndedPhotos() async throws {
        // Arrange
        let harness = try await SendHarness.make(uploadLimit: StatedUploadLimit(bytes: Int64(Self.image.count)))
        let refused = try SendLimitFailureTests.stage(Data(repeating: 7, count: Self.image.count + 1), into: harness.staging)
        try await harness.submit(
            SetRoomPhotoCommand(room: SendHarness.room, image: refused, dimensions: .pixels(width: 64, height: 48)), lane: .serial(.room(SendHarness.room)))
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.photoSettled)
        let queued = try Self.photo(into: harness)
        let succeeded = try Self.photo(into: harness)
        let cancelled = try Self.photo(into: harness)
        try await harness.submit(queued, lane: .serial(.room(SendHarness.room)))
        let succeededIntent = try await harness.submit(succeeded, lane: .serial(.room(SendHarness.room)))
        let cancelledIntent = try await harness.submit(cancelled, lane: .serial(.room(SendHarness.room)))
        try await harness.write { txn throws(StoreFailure) in
            try txn.execute(EndPhotoIntent.succeeded, succeededIntent.bytes, effect: .bookkeeping)
            try txn.execute(EndPhotoIntent.cancelled, cancelledIntent.bytes, effect: .bookkeeping)
        }
        let old = Date(timeIntervalSince1970: 1_000_000)
        for file in [refused, queued.image, succeeded.image, cancelled.image] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.url(in: harness.staging).path(percentEncoded: false))
        }

        // Act
        let report = try await StagedMediaSweep(readers: harness.readers, staging: harness.staging, inbox: harness.inbox)
            .sweep(now: Date(timeIntervalSince1970: 2_000_000))
        let left = try FileManager.default.contentsOfDirectory(atPath: harness.staging.path(percentEncoded: false)).filter { $0 != "spill" }

        // Assert
        #expect(report.unclaimed == [refused.name, succeeded.image.name, cancelled.image.name].sorted())
        #expect(left == [queued.image.name])
    }

    /// A photo command for the harness's room of the image staged into its staging folder, 64 by 48 pixels.
    static func photo(into harness: SendHarness) throws -> SetRoomPhotoCommand {
        SetRoomPhotoCommand(
            room: SendHarness.room, image: try SendLimitFailureTests.stage(image, into: harness.staging), dimensions: .pixels(width: 64, height: 48))
    }

    /// The `m.room.avatar` content of a 64 by 48 PNG of `size` bytes at `url`.
    static func avatar(url: MxcUri?, size: Int) -> JSONValue? {
        guard let url else {
            return nil
        }
        let text = #"{"url":"\#(url.rawValue)","info":{"mimetype":"image/png","size":\#(size),"w":64,"h":48}}"#
        return try? JSONDocument.parse(Array(text.utf8)).root.value()
    }

    /// Whether the photo settled: no `sync.setRoomPhoto` intent is left and no `sync.setState` waits for its `PUT` (the
    /// write was answered and waits for its echo, or none was queued).
    static let photoSettled: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool = { snapshot throws(StoreFailure) in
        let intents = try snapshot.query(SendIntentsProbe.all, NoBindings())
        let pendingWrite = "\(SetStateKind.id.rawValue):\(IntentState.pending.rawValue)"
        return !intents.contains { $0.hasPrefix(SetRoomPhotoKind.id.rawValue + ":") } && !intents.contains(pendingWrite)
    }
}

/// Ends a photo's intent as the engine would, without running it.
enum EndPhotoIntent: StoreStatement {
    /// Marks it succeeded.
    case succeeded
    /// Marks it cancelled.
    case cancelled

    /// The intent ID bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .succeeded: "UPDATE intent SET state = 4 WHERE intent_id = ?"
        case .cancelled: "UPDATE intent SET state = 6 WHERE intent_id = ?"
        }
    }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

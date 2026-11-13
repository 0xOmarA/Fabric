import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricJSON
import FabricMedia
import FabricNet
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The server's `m.upload.size` as the production window composes the account (R031; `authed-content-repo.yaml`
/// "Clients SHOULD use this as a guide when uploading content"; C91): the owner's facts refresh records the limit, the
/// composer's preparer refuses a larger file before staging it, and a larger file already staged is blocked by the
/// send's `checkLimits` step before any media ID or byte is asked for. Under the limit, or with no limit stated, the file
/// uploads. Weaker oracle: the homeserver's answers are scripted as a spec-following server sends them.
///
/// No wait has a clock or a time limit: a test waits for the account's ownership, for commits (`CommitWait`) or, once a
/// file was staged, for the write on the wire (`firstWrite(under:)`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UploadLimitCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")
    /// Another room, whose lane a file let through in `room` cannot hold.
    static let otherRoom = try! RoomId("!room1:fabric.test")
    /// `GET /_matrix/client/v1/media/config`.
    static let configPath = "/_matrix/client/v1/media/config"
    /// `POST /_matrix/media/v1/create`.
    static let createPath = "/_matrix/media/v1/create"
    /// Where every upload's path starts.
    static let uploadPrefix = "/_matrix/media/v3/upload"

    /// The server states 1000 bytes: the composer's 2000-byte file is refused as too large before anything is staged,
    /// and a 2000-byte file already staged ends blocked with the limit in another room; no media ID is created and
    /// nothing is uploaded. The server would refuse such an upload `413 M_TOO_LARGE`, so a file let through ends failed
    /// instead, and the two files are in different rooms, so one let through never holds the other's lane.
    @Test func fileOverTheServersLimitIsBlockedBeforeUpload() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, _ in
            scene.transport.answer(.get, Self.configPath, status: 200, body: #"{"m.upload.size":1000}"#)
            Self.scriptUploads(scene.transport, uploadStatus: 413, uploadBody: #"{"errcode":"M_TOO_LARGE","error":"too large"}"#)
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let limit = await Self.recordedLimit(of: surface, in: open.scene)
        let send = try Self.media(try Self.stage(count: 2_000, for: open), in: Self.otherRoom)

        // Act
        let prepared = await MediaSends(media: surface.media, sends: surface.sends)
            .send(.bytes(Data(repeating: 7, count: 2_000), name: "big.bin"), in: Self.room, thread: .main)
        _ = try await surface.sends.submit(send, origin: .ui)
        let phase = await Self.settledPhase(of: send.transaction, surface: surface, in: open.scene)
        let creates = open.scene.transport.count(.post, Self.createPath)
        let uploads = open.scene.transport.paths(.put, prefix: Self.uploadPrefix).count + open.scene.transport.paths(.post, prefix: Self.uploadPrefix).count
        await open.close()

        // Assert
        #expect(limit == .bytes(1_000))
        #expect(prepared == .notPrepared(.tooLarge(limit: 1_000)))
        #expect(phase == .blocked(.fileTooLarge(limit: 1_000)))
        #expect(creates == 0)
        #expect(uploads == 0)
    }

    /// A 500-byte file under the stated 1000 bytes is staged, its media ID created and its bytes uploaded.
    @Test func fileUnderTheLimitUploads() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.configPath, status: 200, body: #"{"m.upload.size":1000}"#)
            Self.scriptUploads(scene.transport)
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let limit = await Self.recordedLimit(of: surface, in: open.scene)

        // Act
        let prepared = await MediaSends(media: surface.media, sends: surface.sends)
            .send(.bytes(Data(repeating: 7, count: 500), name: "small.bin"), in: Self.room, thread: .main)
        let upload = prepared == .sent ? await open.scene.transport.firstWrite(under: Self.uploadPrefix + "/") : nil
        await open.close()

        // Assert
        #expect(limit == .bytes(1_000))
        #expect(prepared == .sent)
        #expect(upload?.method == .put)
    }

    /// A server that does not serve `/media/config` states no limit: a 2000-byte file is staged and uploaded, the
    /// server's own 413 left to decide.
    @Test func unknownConfigUploads() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.configPath, status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
            Self.scriptUploads(scene.transport)
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let absent = await Self.mediaConfigAbsent(of: surface, in: open.scene)

        // Act
        let prepared = await MediaSends(media: surface.media, sends: surface.sends)
            .send(.bytes(Data(repeating: 7, count: 2_000), name: "big.bin"), in: Self.room, thread: .main)
        let upload = prepared == .sent ? await open.scene.transport.firstWrite(under: Self.uploadPrefix + "/") : nil
        await open.close()

        // Assert
        #expect(absent == true)
        #expect(prepared == .sent)
        #expect(upload?.method == .put)
    }

    /// Answers `create`, the upload to the created ID (`uploadStatus` with `uploadBody`, taken unless said otherwise) and
    /// the message's `PUT` as a server that takes them.
    static func scriptUploads(
        _ transport: CountingTransport, uploadStatus: Int = 200, uploadBody: String = #"{"content_uri":"mxc://fabric.test/upload1"}"#
    ) {
        transport.answer(.post, createPath, status: 200, body: #"{"content_uri":"mxc://fabric.test/upload1"}"#)
        transport.answer(.put, pathPrefix: uploadPrefix + "/", status: uploadStatus, body: uploadBody)
        transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/\(room.rawValue)/send/", status: 200, body: #"{"event_id":"$file:fabric.test"}"#)
    }

    /// The upload limit the account's stored facts hold once the owner's refresh recorded a stated one, read at every
    /// commit of the surface's feed.
    static func recordedLimit(of surface: AccountSurface, in scene: AppScene) async -> UploadLimit? {
        let readers = surface.readers
        return await scene.committed(feed: surface.feed) { () async -> UploadLimit? in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            guard let stored, case .bytes = StoredUploadLimit.limit(of: stored) else {
                return nil
            }
            return StoredUploadLimit.limit(of: stored)
        }
    }

    /// Whether the stored facts recorded that the server does not serve `/media/config`, read at every commit.
    static func mediaConfigAbsent(of surface: AccountSurface, in scene: AppScene) async -> Bool? {
        let readers = surface.readers
        return await scene.committed(feed: surface.feed) { () async -> Bool? in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            guard case .confirmedAbsent? = stored?.values.mediaConfig else {
                return nil
            }
            return true
        }
    }

    /// The phase of `transaction`'s row once it is blocked, failed or sent, read at every commit.
    static func settledPhase(of transaction: TransactionId, surface: AccountSurface, in scene: AppScene) async -> OutgoingPhase? {
        let readers = surface.readers
        return await scene.committed(feed: surface.feed) { () async -> OutgoingPhase? in
            let lookup = try? await readers.read { snapshot throws(StoreFailure) in try OutgoingRows.record(of: transaction, in: snapshot) }.value
            guard case .found(let record)? = lookup else {
                return nil
            }
            switch record.phase {
            case .blocked, .failed, .sent, .withdrawn: return record.phase
            case .queued, .waiting, .uploading, .sending: return nil
            }
        }
    }

    /// `count` bytes staged as ciphertext under a random name in the account's staging folder.
    static func stage(count: Int, for open: OpenWindow) throws -> StagedUpload {
        let staging = StoreLocation(root: open.scene.paths, account: open.account.key).paths.staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let source = try TestScratch.newFolder(named: "source").appending(path: "file", directoryHint: .notDirectory)
        try Data(repeating: 7, count: count).write(to: source)
        var sink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: source), into: &sink)
        let name = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        try Data(sink.bytes).write(to: staging.appending(path: name, directoryHint: .notDirectory))
        return try StagedUpload(name: name, size: Int64(count), mimeType: "application/octet-stream", encryption: encryption)
    }

    /// A file message of `file` into `room`.
    static func media(_ file: StagedUpload, in room: RoomId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.file"), JSONObject.Member(key: "body", value: "big.bin")]),
            kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: nil)))
    }
}

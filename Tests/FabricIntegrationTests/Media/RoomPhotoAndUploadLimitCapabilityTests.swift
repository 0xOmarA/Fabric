import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricJSON
import FabricMedia
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricUI
import FabricWork
import Foundation
import ImageIO
import Testing

/// The room photo and the server's upload limit through the app's production composition against tuwunel (R055,
/// R184, R031; `m.room.avatar.yaml`, `authed-content-repo.yaml`): Room Info's backend on the `AccountSurface` the window
/// opens sets the photo, which another client reads back from the server and downloads, and removes it; and tuwunel's
/// `max_request_size`, which it serves as `m.upload.size`, refuses a larger file before anything is uploaded.
///
/// Nothing waits on a clock: each wait is for the account's next commit (`CommitWait`), and the server is read once the
/// store holds the `m.room.avatar` event the sync's timeline brought back. The wait follows that timeline event, not the
/// room's state map: Fabric asks for `use_state_after`, and tuwunel's `state_after` block for the sync that carries the
/// write has been seen to list another, unchanged key instead (an `m.room.guest_access` repeated, the avatar left out), so
/// the map can lag the server for good while the timeline always carries the event.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct RoomPhotoAndUploadLimitCapabilityTests {
    /// The upload limit tuwunel is configured with: 10 MiB, the smallest `max_request_size` it accepts.
    static let limit = 10 * 1_024 * 1_024
    /// An 8 by 6 opaque PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAGCAYAAAD+Bd/7AAAAEklEQVR4nGMwSjnxHx9mGAoKAJ6TcXHmuvUcAAAAAElFTkSuQmCC")

    /// The account's other device creates a room; the app chooses an 8 by 6 PNG as its photo, then removes it. The first
    /// read-back of `m.room.avatar` names an `mxc` URI whose authenticated download is an 8 by 6 image of the size the
    /// event states, and the second has no `url`.
    @Test func changeRoomPhotoThenRemoveItReadsBack() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a88-photo"), user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let otherDevice = ServerSide(scenario.user, at: scenario.instance.baseURL)
            let room = try await otherDevice.createRoom(inviting: [])
            try await Self.untilStored(surface, "the room") { snapshot throws(StoreFailure) in
                try Self.state("m.room.create", of: room, user: scenario.user.userID, in: snapshot).map { _ in true }
            }
            let file = try TestScratch.newFolder(named: "photo").appending(path: "photo.png", directoryHint: .notDirectory)
            try #require(Self.png).write(to: file)

            // Act
            let set = await surface.forms.settings.apply(.photo(RoomPhotoChoice(file: file)), in: room)
            try await Self.untilStored(surface, "the photo") { snapshot throws(StoreFailure) in
                try Self.newestAvatar(in: room, snapshot).flatMap { $0["url"] == nil ? nil : true }
            }
            let photo = try await Self.served(room, scenario: scenario)
            let removed = await surface.forms.settings.apply(.removePhoto, in: room)
            try await Self.untilStored(surface, "the removal") { snapshot throws(StoreFailure) in
                try Self.newestAvatar(in: room, snapshot).flatMap { $0["url"] == nil ? true : nil }
            }
            let afterRemoval = try await Self.served(room, scenario: scenario)

            // Assert
            #expect(set == .applied)
            #expect(removed == .applied)
            guard case .object(let content) = photo, case .string(let url)? = content["url"], case .object(let info)? = content["info"] else {
                Issue.record("no photo was served: \(photo)")
                return
            }
            let bytes = try await Self.download(try MxcUri(url), scenario: scenario)
            #expect(Self.pixelSize(of: bytes) == [8, 6])
            #expect(info["size"] == .number(JSONNumber(Int64(bytes.count))))
            #expect(info["mimetype"] == .string("image/png"))
            #expect(afterRemoval == .object(JSONObject()))
        }
    }

    /// tuwunel's `max_request_size` of 10 MiB (the smallest it accepts) is served as `m.upload.size`: once the owner
    /// recorded it, the composer refuses a file one byte larger before staging it, and the same file already staged ends
    /// blocked with the limit in another room; the server is never asked for a media ID. The two files are in different
    /// rooms, so a composer's file let through, which then waits for the user at the head of its room's lane, never holds
    /// the staged one back.
    @Test func fileOverTheServersConfiguredMaximumIsRefusedBeforeUpload() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a87-limit", media: .uploadLimit(bytes: Self.limit)), user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let otherDevice = ServerSide(scenario.user, at: scenario.instance.baseURL)
            let room = try await otherDevice.createRoom(inviting: [])
            let otherRoom = try await otherDevice.createRoom(inviting: [])
            let limit = try await Self.untilStored(surface, "the rooms and the limit") { snapshot throws(StoreFailure) -> UploadLimit? in
                let first = try Self.state("m.room.create", of: room, user: scenario.user.userID, in: snapshot)
                let second = try Self.state("m.room.create", of: otherRoom, user: scenario.user.userID, in: snapshot)
                let limit = StoredUploadLimit.limit(of: try ServerFactsRecord.read(in: snapshot))
                guard first != nil, second != nil, case .bytes = limit else {
                    return nil
                }
                return limit
            }
            let send = try Self.media(try Self.stage(count: Self.limit + 1, into: StoreLocation(root: scenario.process.environment.paths, account: surface.key).paths.staging), in: otherRoom)
            let logged = try await scenario.proxy.log().count

            // Act
            let prepared = await MediaSends(media: surface.media, sends: surface.sends)
                .send(.bytes(Data(repeating: 7, count: Self.limit + 1), name: "big.bin"), in: room, thread: .main)
            _ = try await surface.sends.submit(send, origin: .ui)
            let phase = try await Self.untilStored(surface, "the blocked file") { snapshot throws(StoreFailure) -> OutgoingPhase? in
                guard case .found(let record) = try OutgoingRows.record(of: send.transaction, in: snapshot) else {
                    return nil
                }
                switch record.phase {
                case .blocked, .failed, .sent: return record.phase
                case .queued, .waiting, .uploading, .sending: return nil
                }
            }
            let media = try await scenario.proxy.log(since: logged).filter { $0.path.hasPrefix("/_matrix/media/") }

            // Assert
            #expect(limit == .bytes(Int64(Self.limit)))
            #expect(prepared == .notPrepared(.tooLarge(limit: Int64(Self.limit))))
            #expect(phase == .blocked(.fileTooLarge(limit: Int64(Self.limit))))
            #expect(media.isEmpty)
        }
    }

    /// The content of the room's state `type` in the store, or nil while it has none.
    nonisolated static func state(_ type: String, of room: RoomId, user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONObject? {
        guard case .content(let view) = try RoomFacts(account: user).state(type, of: room, in: snapshot), case .object(let object) = try? view.value() else {
            return nil
        }
        return object
    }

    /// The content of the newest `m.room.avatar` event the store holds for `room`, or nil while it holds none.
    nonisolated static func newestAvatar(in room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONObject? {
        guard let raw = try snapshot.query(NewestAvatarEventProbe.ofRoom, room.rawValue).first,
            case .object(let event)? = try? JSONDocument.parse(Array(raw.utf8)).root.value(), case .object(let content)? = event["content"]
        else {
            return nil
        }
        return content
    }

    /// `m.room.avatar`'s content as the server serves it to the account's other client.
    static func served(_ room: RoomId, scenario: AppSurfaceScenario) async throws -> JSONValue {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/state/m.room.avatar/"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: scenario.user)
            .requiring(status: 200..<300, path: "state m.room.avatar")
        return try response.document().root.value()
    }

    /// The bytes the server serves for `uri`, through the authenticated download.
    static func download(_ uri: MxcUri, scenario: AppSurfaceScenario) async throws -> [UInt8] {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v1/media/download/\(uri.server.rawValue)/\(uri.mediaId)"), as: scenario.user
        ).requiring(status: 200..<300, path: "download")
        return Array(response.body)
    }

    /// The pixel size of the image `bytes` decode as; empty when they are not an image.
    static func pixelSize(of bytes: [UInt8]) -> [Int] {
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return []
        }
        return [image.width, image.height]
    }

    /// The first value `read` finds, read now and after each of the account's commits.
    @discardableResult
    static func untilStored<Value: Sendable>(
        _ surface: AccountSurface, _ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let readers = surface.readers
        guard let found = await CommitWait.until(feed: surface.feed, { () async -> Value? in (try? await readers.read(read).value) ?? nil }) else {
            throw CapabilityWaitError.stoppedWaiting(what)
        }
        return found
    }

    /// `count` bytes staged as ciphertext under a random name in `staging`.
    static func stage(count: Int, into staging: URL) throws -> StagedUpload {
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

    /// `text` as one path segment.
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? text
    }
}

/// The raw JSON of a room's newest stored `m.room.avatar` event, whichever way it arrived.
private enum NewestAvatarEventProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The event's JSON.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT CAST(e.raw AS TEXT) FROM event AS e JOIN room_ref AS r ON r.room_nid = e.room_nid
        WHERE r.room_id = ?1 AND e.type = 'm.room.avatar' ORDER BY e.event_nid DESC LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

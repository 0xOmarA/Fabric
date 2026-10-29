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

/// A media ID the server let expire is replaced, not resent to (R181; `content-repo.yaml` createContent's
/// `unused_expires_at` and uploadContentToMXC's 404 "The MXC ID has expired"): the part gets a new ID from `create`
/// once, a thumbnail is re-created rather than dropped, a replacement that expires too fails the item unless the user's
/// Try Again came since, and a stated expiry that passed on the homeserver's clock skips the dead ID without sending its
/// bytes. Every run stops at the commit that settles the item (`SendHarness.runEngine(on:until:)`), on a clock nothing
/// moves.
@Suite(.scratchDirectory)
struct MediaIdExpiryTests {
    /// The first upload of the file to its media ID answers `404 M_NOT_FOUND`: a second `create`, the file's bytes go to
    /// the new ID, the event's `url` is the new ID, and the item is sent without waiting for the user.
    @Test func expiredMediaIdIsReplacedAndTheFileStillSends() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.expireUploads(of: .original, count: 1)
        let send = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        let row = try await harness.outgoing(send.transaction)
        let created = harness.server.createdMedia
        let uploads = harness.server.uploads

        // Assert
        #expect(created.count == 2)
        #expect(uploads.map(\.uri) == created)
        #expect(uploads.map(\.expired) == [true, false])
        #expect(try Self.sentURL(in: harness) == created.last?.rawValue)
        #expect(SendFailureTests.phase(of: row) == .sent(try EventId("$\(send.transaction.rawValue)")))
    }

    /// The thumbnail's upload answers `404 M_NOT_FOUND`: it gets a new media ID and the event still carries
    /// `thumbnail_url` at that ID, instead of going out without its thumbnail.
    @Test func expiredThumbnailIdIsRecreatedNotSkipped() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.expireUploads(of: .thumbnail, count: 1)
        let file = try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging)
        let thumbnail = try SendLimitFailureTests.stage(Data("small".utf8), into: harness.staging)
        let send = try Self.media(file, thumbnail: thumbnail)
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        let thumbnails = harness.server.uploads.filter { $0.part == .thumbnail }

        // Assert
        #expect(thumbnails.map(\.expired) == [true, false])
        #expect(harness.server.createdMedia.count == 3)
        #expect(try Self.sentThumbnailURL(in: harness) == thumbnails.last?.uri.rawValue)
    }

    /// Both the media ID and its replacement answer `404 M_NOT_FOUND`: exactly two `create`s, no third, and the item fails
    /// with `M_NOT_FOUND`, its intent waiting for the user; the message is never sent.
    @Test func secondNotFoundOnAReplacementIdFails() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.expireUploads(of: .original, count: 2)
        let send = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        let row = try await harness.outgoing(send.transaction)
        let intents = try await harness.intents()

        // Assert
        #expect(harness.server.createdMedia.count == 2)
        #expect(harness.server.uploads.map(\.expired) == [true, true])
        #expect(SendFailureTests.phase(of: row) == .failed(.rejected(try ErrorCode("M_NOT_FOUND"))))
        #expect(intents == ["\(SendRoomEventKind.id.rawValue):\(IntentState.failed.rawValue)"])
        #expect(harness.server.puts.isEmpty)
    }

    /// After the replacement expired too and the item failed, the user's Try Again reserves a third media ID rather than
    /// sending the bytes to the dead one again and again, and the message is sent with the third ID.
    @Test func tryAgainAfterTwoExpiredIdsReservesAThirdOne() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.expireUploads(of: .original, count: 3)
        let send = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: send.transaction), lane: .independent)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        let created = harness.server.createdMedia
        let uploads = harness.server.uploads

        // Assert
        #expect(created.count == 3)
        #expect(uploads.map(\.expired) == [true, true, true, false])
        #expect(uploads.last?.uri == created.last)
        #expect(try Self.sentURL(in: harness) == created.last?.rawValue)
    }

    /// `create` states an `unused_expires_at` already passed on the homeserver's clock when the upload is due: no byte
    /// goes to that ID, a second `create` reserves another, and the file is uploaded once, to it.
    @Test func passedUnusedExpiresAtSkipsThePutToTheOldId() async throws {
        // Arrange
        let clock = SteppedHomeserverClock()
        let harness = try await SendHarness.make(homeserverClock: clock)
        let now = clock.current.milliseconds
        harness.server.stateUnusedExpiry([now - 1, now + 86_400_000])
        let send = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        let created = harness.server.createdMedia
        let uploads = harness.server.uploads

        // Assert
        #expect(created.count == 2)
        #expect(uploads.map(\.uri) == Array(created.dropFirst()))
        #expect(try Self.sentURL(in: harness) == created.last?.rawValue)
    }

    /// A media ID whose stated `unused_expires_at` is still ahead on the homeserver's clock is used as it is: one
    /// `create`, one upload to it.
    @Test func unusedExpiresAtStillAheadUploadsToTheReservedId() async throws {
        // Arrange
        let clock = SteppedHomeserverClock()
        let harness = try await SendHarness.make(homeserverClock: clock)
        let now = clock.current.milliseconds
        harness.server.stateUnusedExpiry([now + 1])
        let send = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))

        // Assert
        #expect(harness.server.createdMedia.count == 1)
        #expect(harness.server.uploads.map(\.uri) == harness.server.createdMedia)
    }

    /// A `403 M_FORBIDDEN` on the upload is still a refusal like any other: one `create`, no replacement, and the item
    /// fails with the server's code.
    @Test func forbiddenUploadStillFails() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuseUploads(with: .forbidden, status: 403)
        let send = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        let row = try await harness.outgoing(send.transaction)

        // Assert
        #expect(harness.server.createdMedia.count == 1)
        #expect(SendFailureTests.phase(of: row) == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(harness.server.puts.isEmpty)
    }

    /// A media message of `file` with `thumbnail` into the harness's room.
    static func media(_ file: StagedUpload, thumbnail: StagedUpload) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.image"), JSONObject.Member(key: "body", value: "p.png")]),
            kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: thumbnail)))
    }

    /// The `url` of the one message the server was sent.
    static func sentURL(in harness: SendHarness) throws -> String? {
        guard case .object(let content)? = try sentContent(in: harness), case .string(let url)? = content["url"] else {
            return nil
        }
        return url
    }

    /// The `info.thumbnail_url` of the one message the server was sent.
    static func sentThumbnailURL(in harness: SendHarness) throws -> String? {
        guard case .object(let content)? = try sentContent(in: harness), case .object(let info)? = content["info"],
            case .string(let url)? = info["thumbnail_url"]
        else {
            return nil
        }
        return url
    }

    /// The content of the one message the server was sent.
    private static func sentContent(in harness: SendHarness) throws -> JSONValue? {
        guard let put = harness.server.puts.first, harness.server.puts.count == 1 else {
            return nil
        }
        return try JSONDocument.parse(put.body).root.value()
    }
}

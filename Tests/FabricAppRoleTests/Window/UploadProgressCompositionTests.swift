import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// An upload's live progress reaches the window's echo through the production composition (ES 1.3.8, DESIGN 3.11.8 and
/// 3.12.1; [C42] and [C56]): the process's request coordinator counts the bytes of the held upload on its transfer board,
/// the window's timeline follows the item's file there, and the echo's `uploading(done:total:)` is the live figure the
/// media's progress bar and the composer's upload row draw, while the item's row records nothing between the file's start
/// and end (DC 12.3). An image's thumbnail goes up before its file, and the window counts each part once, dropping a
/// refused thumbnail's count with it (`LiveUploadCounts`, C91). Weaker oracle: the homeserver's answers are scripted as a
/// spec-following server sends them, the wire reports the body's bytes leaving as URL loading does
/// (`HeldTransport.reportSent`), and an image's file and thumbnail are staged as the composer's preparer leaves them,
/// with sizes of the test's choosing.
///
/// No wait has a clock or a time limit: each waits at the scene's rest for the window's model or the wire, and a wait for
/// rest alone (`rest()`) must end `.resting`, so a rest the rest rule refuses (`exchangesUnmatched`, CR-W13-168) fails
/// the test there. The one clock move is the board's 100 ms between two publications of one file, on the scene's clock. A thumbnail's answer follows
/// its reported count with no clock move between, as the board publishes an upload's answer bytes only when due.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UploadProgressCompositionTests {
    /// `GET /_matrix/client/v1/media/config`.
    static let configPath = "/_matrix/client/v1/media/config"
    /// `POST /_matrix/media/v1/create`.
    static let createPath = "/_matrix/media/v1/create"
    /// Where the upload's `PUT` to its created media ID starts.
    static let uploadPrefix = "/_matrix/media/v3/upload/"
    /// The `PUT` of an image's thumbnail to the media ID the first `create` gives it.
    static let thumbnailPath = "/_matrix/media/v3/upload/fabric.test/thumb"
    /// The `PUT` of an image's file to the media ID the second `create` gives it.
    static let filePath = "/_matrix/media/v3/upload/fabric.test/plan"
    /// The event the server gives the file's message.
    static let event = try! EventId("$plan:fabric.test")
    /// The file: 1,000 bytes, so a percentage is a whole count of them.
    static let file = Data(repeating: 7, count: 1_000)
    /// The least time between two publications of one transfer on the board (ES 1.3.8: at most ten a second).
    static let boardInterval = Duration.milliseconds(100)

    /// The wire reports 40 percent of the held upload's body sent: the window's echo shows 400 of 1,000 bytes while the
    /// item's row still records none; the whole body sent shows 1,000 of 1,000 while the server has not answered; the
    /// server's answer lets the message go and the echo shows it sent. A window that does not follow the board shows the
    /// row's 0 bytes until the upload ends.
    @Test func heldUploadShowsTheBoardsCountUntilItIsSent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in Self.scriptServer(scene.transport) }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        await open.openRoom(room)
        let outcome = await open.session.mediaSends.send(.bytes(Self.file, name: "plan.pdf"), in: room, placement: .main, caption: .none)
        _ = await open.scene.transport.firstWrite(under: Self.uploadPrefix)
        await open.scene.settle { Self.shownPhase(in: open) == .uploading(done: 0, total: 1_000) }

        // Act
        let fortyPercent = open.scene.transport.reportSent(percent: 40, of: .put, pathPrefix: Self.uploadPrefix)
        await open.scene.settle { Self.shownDone(in: open) > 0 }
        let shownAtForty = Self.shownPhase(in: open)
        let recordedAtForty = try await Self.recordedPhase(in: open, room: room)
        await open.scene.time.advance(by: Self.boardInterval)
        let wholeBody = open.scene.transport.reportSent(percent: 100, of: .put, pathPrefix: Self.uploadPrefix)
        await open.scene.settle { Self.shownDone(in: open) > 400 }
        let shownWhenSentWhole = Self.shownPhase(in: open)
        open.scene.transport.answer(.put, pathPrefix: Self.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { if case .sent = Self.shownPhase(in: open) { true } else { false } }
        let shownAtTheEnd = Self.shownPhase(in: open)
        await open.close()

        // Assert
        #expect(outcome == .sent)
        #expect(fortyPercent == [400])
        #expect(shownAtForty == .uploading(done: 400, total: 1_000))
        #expect(recordedAtForty == .uploading(done: 0, total: 1_000))
        #expect(wholeBody == [1_000])
        #expect(shownWhenSentWhole == .uploading(done: 1_000, total: 1_000))
        #expect(shownAtTheEnd == .sent(Self.event))
    }

    /// The window follows an uploading echo's two files with two tasks of its own, counted in the system's census and in
    /// the timeline model's own tasks, and both end once the echo leaves `uploading`: after the message is sent the census
    /// and the model each count exactly two tasks fewer than while the upload was held. A window that kept following a
    /// sent echo would count as many, and a model that left its followers out of its tasks would count none fewer.
    @Test func uploadFollowersEndOnceTheEchoIsSent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in Self.scriptServer(scene.transport) }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        await open.openRoom(room)
        let outcome = await open.session.mediaSends.send(.bytes(Self.file, name: "plan.pdf"), in: room, placement: .main, caption: .none)
        _ = await open.scene.transport.firstWrite(under: Self.uploadPrefix)
        open.scene.transport.reportSent(percent: 40, of: .put, pathPrefix: Self.uploadPrefix)
        await open.scene.settle { Self.shownDone(in: open) == 400 }
        let tasks = open.scene.system.census.counter(CensusName("tasks.modelTasks"))
        let model = try #require(open.window.timeline.model)
        let restWhileHeld = await open.scene.rest()
        let whileHeld = tasks.current
        let modelWhileHeld = model.runningTasks

        // Act
        open.scene.transport.answer(.put, pathPrefix: Self.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { if case .sent = Self.shownPhase(in: open) { true } else { false } }
        let restAfterSent = await open.scene.rest()
        let afterSent = tasks.current
        let modelAfterSent = model.runningTasks
        await open.close()

        // Assert
        #expect(outcome == .sent)
        #expect(restWhileHeld == .resting)
        #expect(restAfterSent == .resting)
        #expect(whileHeld - afterSent == 2)
        #expect(modelWhileHeld - modelAfterSent == 2)
    }

    /// An image's 200-byte thumbnail goes up before its 1,000-byte file and each part counts once: half the thumbnail
    /// sent shows 100 of 1,200 bytes; once the server took the thumbnail, its row records the 200 bytes and the window
    /// shows 200 while the file reports nothing (the thumbnail's last count, its whole size, is not added to the recorded
    /// thumbnail again); 40 percent of the file shows 600; the server's answer to the file lets the message go. A window
    /// that took the thumbnail's counts for the file's would show 400 once the thumbnail is recorded.
    @Test func thumbnailCountsOnceBeforeTheFile() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in Self.scriptImageServer(scene.transport) }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        await open.openRoom(room)
        _ = try await open.session.surface.sends.submit(try Self.image(in: room, open: open), origin: .ui)
        _ = await open.scene.transport.firstWrite(under: Self.thumbnailPath)
        await open.scene.settle { Self.shownPhase(in: open) == .uploading(done: 0, total: 1_200) }

        // Act
        let halfThumbnail = open.scene.transport.reportSent(percent: 50, of: .put, pathPrefix: Self.thumbnailPath)
        await open.scene.settle { Self.shownDone(in: open) > 0 }
        let shownWhileThumbnailUploads = Self.shownPhase(in: open)
        open.scene.transport.answer(.put, pathPrefix: Self.thumbnailPath, status: 200, body: "{}")
        await open.scene.transport.waitForRequests(1, .put, prefix: Self.filePath)
        let restOnceThumbnailIsUp = await open.scene.rest()
        let shownOnceThumbnailIsUp = Self.shownPhase(in: open)
        let recordedOnceThumbnailIsUp = try await Self.recordedPhase(in: open, room: room)
        let fortyPercent = open.scene.transport.reportSent(percent: 40, of: .put, pathPrefix: Self.filePath)
        await open.scene.settle { Self.shownPhase(in: open) != shownOnceThumbnailIsUp }
        let shownAtFileForty = Self.shownPhase(in: open)
        open.scene.transport.answer(.put, pathPrefix: Self.filePath, status: 200, body: "{}")
        await open.scene.settle { if case .sent = Self.shownPhase(in: open) { true } else { false } }
        let shownAtTheEnd = Self.shownPhase(in: open)
        await open.close()

        // Assert
        #expect(halfThumbnail == [100])
        #expect(shownWhileThumbnailUploads == .uploading(done: 100, total: 1_200))
        #expect(restOnceThumbnailIsUp == .resting)
        #expect(recordedOnceThumbnailIsUp == .uploading(done: 200, total: 1_200))
        #expect(shownOnceThumbnailIsUp == .uploading(done: 200, total: 1_200))
        #expect(fortyPercent == [400])
        #expect(shownAtFileForty == .uploading(done: 600, total: 1_200))
        #expect(shownAtTheEnd == .sent(Self.event))
    }

    /// A thumbnail the server refuses leaves the figure with its count (C91): half the 200-byte thumbnail sent shows 100
    /// of 1,200 bytes; the server refuses it `413 M_TOO_LARGE`, the message goes without it, and the row records 0 of the
    /// file's 1,000 bytes, which the window shows; 40 percent of the file shows 400 of 1,000. A window that kept the
    /// refused thumbnail's count would show 100 more, and one that kept the earlier total would show it of 1,200.
    @Test func refusedThumbnailLeavesTheFigureWithItsCount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in Self.scriptImageServer(scene.transport) }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        await open.openRoom(room)
        _ = try await open.session.surface.sends.submit(try Self.image(in: room, open: open), origin: .ui)
        _ = await open.scene.transport.firstWrite(under: Self.thumbnailPath)
        await open.scene.settle { Self.shownPhase(in: open) == .uploading(done: 0, total: 1_200) }
        let halfThumbnail = open.scene.transport.reportSent(percent: 50, of: .put, pathPrefix: Self.thumbnailPath)
        await open.scene.settle { Self.shownDone(in: open) > 0 }
        let shownWhileThumbnailUploads = Self.shownPhase(in: open)

        // Act
        open.scene.transport.answer(.put, pathPrefix: Self.thumbnailPath, status: 413, body: #"{"errcode":"M_TOO_LARGE","error":"too large"}"#)
        await open.scene.transport.waitForRequests(1, .put, prefix: Self.filePath)
        let restOnceRefused = await open.scene.rest()
        let shownOnceRefused = Self.shownPhase(in: open)
        let recordedOnceRefused = try await Self.recordedPhase(in: open, room: room)
        let fortyPercent = open.scene.transport.reportSent(percent: 40, of: .put, pathPrefix: Self.filePath)
        await open.scene.settle { Self.shownPhase(in: open) != shownOnceRefused }
        let shownAtFileForty = Self.shownPhase(in: open)
        open.scene.transport.answer(.put, pathPrefix: Self.filePath, status: 200, body: "{}")
        await open.scene.settle { if case .sent = Self.shownPhase(in: open) { true } else { false } }
        let shownAtTheEnd = Self.shownPhase(in: open)
        await open.close()

        // Assert
        #expect(halfThumbnail == [100])
        #expect(shownWhileThumbnailUploads == .uploading(done: 100, total: 1_200))
        #expect(restOnceRefused == .resting)
        #expect(recordedOnceRefused == .uploading(done: 0, total: 1_000))
        #expect(shownOnceRefused == .uploading(done: 0, total: 1_000))
        #expect(fortyPercent == [400])
        #expect(shownAtFileForty == .uploading(done: 400, total: 1_000))
        #expect(shownAtTheEnd == .sent(Self.event))
    }

    /// Answers the media config as a server that serves none, `create` and the message's `PUT`, and leaves the upload's
    /// `PUT` held until a test answers it.
    static func scriptServer(_ transport: CountingTransport) {
        transport.answer(.get, configPath, status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
        transport.answer(.post, createPath, status: 200, body: #"{"content_uri":"mxc://fabric.test/plan"}"#)
        transport.answer(
            .put, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/send/", status: 200, body: #"{"event_id":"\#(event.rawValue)"}"#)
    }

    /// `scriptServer`, with the first `create` giving the thumbnail of an image its own media ID (`thumbnailPath`), so the
    /// thumbnail's `PUT` and the file's are held apart.
    static func scriptImageServer(_ transport: CountingTransport) {
        scriptServer(transport)
        transport.answerOnce(.post, createPath, status: 200, body: #"{"content_uri":"mxc://fabric.test/thumb"}"#)
    }

    /// An image message into `room` of a 1,000-byte file and its 200-byte thumbnail, staged in the account's staging folder
    /// as the composer's preparer leaves an image it made a thumbnail of.
    static func image(in room: RoomId, open: OpenWindow) throws -> SendRoomEventCommand {
        let file = try UploadLimitCompositionTests.stage(count: 1_000, for: open)
        let thumbnail = try UploadLimitCompositionTests.stage(count: 200, for: open)
        return SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.image"), JSONObject.Member(key: "body", value: "beach.jpg")]),
            kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: thumbnail)))
    }

    /// The phase the window's timeline shows for its one echo, the media message, none while it shows none.
    static func shownPhase(in open: OpenWindow) -> OutgoingPhase? {
        open.window.timeline.model?.echoes.lazy.compactMap { row -> OutgoingPhase? in
            guard case .outgoing(let echo) = row.content else {
                return nil
            }
            return echo.phase
        }.first
    }

    /// The bytes the window's echo shows uploaded, 0 while it is not uploading.
    static func shownDone(in open: OpenWindow) -> Int64 {
        guard case .uploading(let done, _)? = shownPhase(in: open) else {
            return 0
        }
        return done
    }

    /// The phase the row of the room's one outgoing item, the media message, records, read from the account's outgoing
    /// items.
    static func recordedPhase(in open: OpenWindow, room: RoomId) async throws -> OutgoingPhase? {
        try await open.session.surface.echoes.echoes(in: room).first?.phase
    }
}

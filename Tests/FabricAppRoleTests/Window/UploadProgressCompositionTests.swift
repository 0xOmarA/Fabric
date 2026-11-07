import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// An upload's live progress reaches the window's echo through the production composition (ES 1.3.8, DESIGN 3.11.8 and
/// 3.12.1; [C42] and [C56]): the process's request coordinator counts the bytes of the held upload on its transfer board,
/// the window's timeline follows the item's file there, and the echo's `uploading(done:total:)` is the live figure the
/// media's progress bar and the composer's upload row draw, while the item's row records nothing between the file's start
/// and end (DC 12.3). Weaker oracle: the homeserver's answers are scripted as a spec-following server sends them, and the
/// wire reports the body's bytes leaving as URL loading does (`HeldTransport.reportSent`).
///
/// No wait has a clock or a time limit: each waits at the scene's rest for the window's model or the wire. The one clock
/// move is the board's 100 ms between two publications of one file, on the scene's clock.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UploadProgressCompositionTests {
    /// `GET /_matrix/client/v1/media/config`.
    static let configPath = "/_matrix/client/v1/media/config"
    /// `POST /_matrix/media/v1/create`.
    static let createPath = "/_matrix/media/v1/create"
    /// Where the upload's `PUT` to its created media ID starts.
    static let uploadPrefix = "/_matrix/media/v3/upload/"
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

    /// The window follows an uploading echo's two files with two tasks of its own, counted in the system's census, and
    /// both end once the echo leaves `uploading`: after the message is sent the census counts exactly two model tasks
    /// fewer than while the upload was held. A window that kept following a sent echo would count as many.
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
        _ = await open.scene.rest()
        let whileHeld = tasks.current

        // Act
        open.scene.transport.answer(.put, pathPrefix: Self.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { if case .sent = Self.shownPhase(in: open) { true } else { false } }
        _ = await open.scene.rest()
        let afterSent = tasks.current
        await open.close()

        // Assert
        #expect(outcome == .sent)
        #expect(whileHeld - afterSent == 2)
    }

    /// Answers the media config as a server that serves none, `create` and the message's `PUT`, and leaves the upload's
    /// `PUT` held until a test answers it.
    static func scriptServer(_ transport: CountingTransport) {
        transport.answer(.get, configPath, status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
        transport.answer(.post, createPath, status: 200, body: #"{"content_uri":"mxc://fabric.test/plan"}"#)
        transport.answer(
            .put, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/send/", status: 200, body: #"{"event_id":"\#(event.rawValue)"}"#)
    }

    /// The phase the window's timeline shows for its one echo, the file's message, none while it shows none.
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

    /// The phase the row of the room's one outgoing item, the file's message, records, read from the account's outgoing
    /// items.
    static func recordedPhase(in open: OpenWindow, room: RoomId) async throws -> OutgoingPhase? {
        try await open.session.surface.echoes.echoes(in: room).first?.phase
    }
}

import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// R10's New line over the production composition (the lead's decision 2026-11-22): it follows what the person has read
/// on any device while the window is away (not key and visible), so coming back after new messages puts it above the
/// first of those, never above messages read elsewhere; while the person may be reading, a receipt of their own keeps it
/// where it is. The window is away by hand (`notAttended`) and gets no frame while hidden (`frames.covered`), so no read
/// runs while it is away, whatever the Mac's load.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NewLineFollowsReadsElsewhereTests {
    /// The conversation.
    nonisolated static let room = "!elsewhere:example.org"

    /// A conversation opened with `messages` from Alice, read up to `$seed`, in a window the person reads (key and
    /// visible), every read of its timeline ended.
    struct Opened {
        /// The scene.
        let scene: AppScene
        /// The composition.
        let composition: AppComposition
        /// Its run.
        let run: Task<AppRunEnd, Never>
        /// The window.
        let window: MainWindowController
        /// The conversation's timeline.
        let model: TimelineModel
    }

    /// Opens the conversation with `messages`, the first sync's batch named `start`.
    static func open(messages: [String]) async throws -> Opened {
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(
            from: nil, with: try AppScene.syncResponse(next: "start", room: room, messages: messages, joining: true, receipt: try EventId("$seed"))))
        await scene.settle { scene.syncParked(from: "start") }
        let window = try #require(composition.window)
        let session = try #require(window.session)
        let roomId = try RoomId(room)
        window.publisher.windowChanged(.keyAndVisible)
        await scene.settled { session.open(roomId, origin: .keyboard) }
        await scene.settle { window.timeline.displayed.contains { $0.id == .readMarker } }
        let model = try #require(window.timeline.model)
        await scene.settle { AnnouncementsCompositionTests.readsEnded(of: model) }
        return Opened(scene: scene, composition: composition, run: run, window: window, model: model)
    }

    /// The message the New line stands over in `rows`, nil without a line.
    static func underTheLine(_ rows: [TimelineItem]) -> EventId? {
        guard let line = rows.firstIndex(where: { $0.id == .readMarker }) else {
            return nil
        }
        return rows[(line + 1)...].lazy.compactMap(\.shownEvent).first
    }

    /// Hides the window (away and no frame), answers each sync of `syncs` (from the batch before it to its own `next`) and
    /// waits until the sync after the last is asked for, then brings the window back and waits until `shown` is drawn
    /// and every read of the timeline ended; the rows then.
    static func awayWhile(_ opened: Opened, syncs: [(next: String, messages: [String], receipt: EventId?)], shown: EventId) async throws
        -> [TimelineItem]
    {
        let scene = opened.scene
        let window = opened.window
        window.publisher.windowChanged(.notAttended)
        scene.frames.covered = true
        var from = "start"
        for sync in syncs {
            #expect(scene.answerSync(
                from: from, with: try AppScene.syncResponse(next: sync.next, room: room, messages: sync.messages, joining: false, receipt: sync.receipt)))
            await scene.settle { scene.syncParked(from: sync.next) }
            from = sync.next
        }
        scene.frames.covered = false
        window.publisher.windowChanged(.keyAndVisible)
        await scene.settle {
            window.timeline.displayed.contains { $0.shownEvent == shown } && AnnouncementsCompositionTests.readsEnded(of: opened.model)
        }
        return window.timeline.displayed
    }

    /// The person reads everything on their phone while the Mac's window is hidden (the receipt moves to `$opening`, the
    /// newest message), then Alice sends `$one` and `$two`, and the person comes back: the New line stands over `$one`,
    /// not over `$opening`, which they read. No read ran while the store counted nothing unread: the window had no frame
    /// until it came back, and its one read then saw both syncs at once.
    @Test func comingBackAfterReadingElsewhereShowsTheLineOverTheNewMessagesOnly() async throws {
        // Arrange
        let opened = try await Self.open(messages: ["seed", "opening"])
        let before = Self.underTheLine(opened.window.timeline.displayed)

        // Act
        let rows = try await Self.awayWhile(
            opened, syncs: [(next: "read", messages: [], receipt: try EventId("$opening")), (next: "new", messages: ["one", "two"], receipt: nil)],
            shown: try EventId("$two"))
        _ = await opened.scene.quit(opened.composition, run: opened.run)

        // Assert
        #expect(before == (try EventId("$opening")))
        #expect(Self.underTheLine(rows) == (try EventId("$one")), "\(rows.map(\.id))")
    }

    /// The receipt from the phone and the new messages come in one sync while the window is hidden (a Mac back from
    /// sleep): the store never counted nothing unread, and the New line still stands over `$one`, the first message the
    /// person has not read.
    @Test func aReceiptAndNewMessagesInOneSyncWhileAwayShowTheLineOverTheNewMessages() async throws {
        // Arrange
        let opened = try await Self.open(messages: ["seed", "opening"])
        let before = Self.underTheLine(opened.window.timeline.displayed)

        // Act
        let rows = try await Self.awayWhile(
            opened, syncs: [(next: "new", messages: ["one", "two"], receipt: try EventId("$opening"))], shown: try EventId("$two"))
        _ = await opened.scene.quit(opened.composition, run: opened.run)

        // Assert
        #expect(before == (try EventId("$opening")))
        #expect(Self.underTheLine(rows) == (try EventId("$one")), "\(rows.map(\.id))")
    }

    /// While the person reads the window (key and visible, frames drawn), a receipt of their own moving to `$one` is read
    /// by the timeline and the New line stays over `$opening`, where they are reading from.
    @Test func aReceiptOfTheirOwnWhileTheyReadKeepsTheLine() async throws {
        // Arrange
        let opened = try await Self.open(messages: ["seed", "opening", "one", "two"])
        let scene = opened.scene
        let model = opened.model
        let before = Self.underTheLine(opened.window.timeline.displayed)
        let reads = model.statistics.readsStarted

        // Act
        #expect(scene.answerSync(
            from: "start", with: try AppScene.syncResponse(next: "read", room: Self.room, messages: [], joining: false, receipt: try EventId("$one"))))
        await scene.settle {
            scene.syncParked(from: "read") && model.statistics.readsStarted > reads && AnnouncementsCompositionTests.readsEnded(of: model)
        }
        let rows = opened.window.timeline.displayed
        _ = await scene.quit(opened.composition, run: opened.run)

        // Assert
        #expect(before == (try EventId("$opening")))
        #expect(Self.underTheLine(rows) == (try EventId("$opening")), "\(rows.map(\.id))")
    }
}

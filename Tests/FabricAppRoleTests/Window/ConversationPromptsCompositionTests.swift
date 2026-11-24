import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A question about one conversation belongs to it (once-and-order audit 5, T-9, grade A): Location's sheet names the
/// conversation the position goes to; a position read after the window moved to another conversation shows nothing; the
/// sheet showing when the window moves closes and sends nothing; a position taken in a thread's message box goes into
/// that thread, and its sheet says so, whatever the window shows of the conversation by Send; the same holds for a
/// message's Delete. Every check reads what reached the server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationPromptsCompositionTests {
    /// Where the scene's Mac is.
    static let here = FixedLocationSource.at(latitude: 51.5007, longitude: -0.1246, accuracy: 35)

    /// A window over two rooms whose location source answers `here`, owned by this process, showing the first room.
    static func launch() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, location: here)
        await open.waitUntilOwned()
        try await open.showHeader(of: open.rooms[0])
        return open
    }

    /// The rooms of `open` to which the server received an `m.location` message, once for each message.
    static func locationsSent(in open: OpenWindow) -> [RoomId] {
        open.rooms.flatMap { room in
            open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").filter {
                String(decoding: $0.body, as: UTF8.self).contains("m.location")
            }.map { _ in room }
        }
    }

    /// Location confirmed in the conversation it was started in sends the position there, and its sheet named it: the
    /// control that shows the rest of this suite drops something on purpose, not by accident.
    @Test func locationConfirmedWhereItWasStartedSendsThere() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        open.scene.prompts.holds = true
        let composer = try #require(window.pane.composer)

        // Act
        window.shareLocation(from: composer)
        await open.scene.settle { open.scene.prompts.held.contains { $0.isOpen } }
        let preview = open.scene.prompts.locationPreviews.last
        open.scene.prompts.held.last?.answer(.confirmed)
        await open.scene.settle { window.statistics.locationsSent == 1 }
        await open.scene.settle { !Self.locationsSent(in: open).isEmpty }
        let sent = Self.locationsSent(in: open)
        await open.close()

        // Assert
        #expect(preview?.conversation == "Room 0")
        #expect(preview?.inThread == false)
        #expect(preview?.title == L10n.locationConfirmTitle(conversation: "Room 0"), "\(String(describing: preview?.title))")
        #expect(sent == [open.rooms[0]], "\(sent)")
    }

    /// The position is read slowly (held here, as macOS's first permission prompt holds it), and meanwhile the person
    /// opens the other conversation: the position read for the first shows no sheet over the second and sends nothing.
    @Test func aPositionReadAfterTheWindowMovedShowsNothing() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let composer = try #require(window.pane.composer)
        let held = HeldFirstPass()
        window.positionRead = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.shareLocation(from: composer)
        await open.scene.settle { held.gate.waiting == 1 }
        try await open.showHeader(of: open.rooms[1])

        // Act
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let sheets = open.scene.prompts.locationPreviews
        let counted = window.statistics.locationsSent
        let sent = Self.locationsSent(in: open)
        await open.close()

        // Assert
        #expect(sheets.isEmpty, "a sheet showed over the other conversation: \(sheets)")
        #expect(counted == 0)
        #expect(sent.isEmpty, "\(sent)")
    }

    /// A failure in the first composition clears its progress and cannot ask anything over the next one.
    @Test(arguments: [LocationFixOutcome.refused(.restricted), .failed(.unavailable)])
    func aLocationFailureAfterNavigationShowsNothing(outcome: LocationFixOutcome) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, location: FixedLocationSource(outcome))
        let window = open.window
        await open.waitUntilOwned()
        try await open.showHeader(of: try #require(open.rooms.first))
        let composer = try #require(window.pane.composer)
        let held = HeldFirstPass()
        window.positionRead = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let before = open.scene.prompts.askedOn.count

        // Act
        window.shareLocation(from: composer)
        await open.scene.settle { held.gate.waiting == 1 }
        let waiting = composer.isReadingLocation
        let menu = window.pane.composerSurface.addMenu()
        let busy = menu.items.first { $0.title == L10n.composerLocationReading() }
        try await open.showHeader(of: try #require(open.rooms.last))
        held.gate.release()
        await open.scene.settle { !composer.isReadingLocation }
        _ = await open.scene.rest()
        let after = open.scene.prompts.askedOn.count
        await open.close()

        // Assert
        #expect(waiting && busy?.isEnabled == false)
        #expect(before == after)
    }

    /// The Location sheet shows for the first conversation, and the window moves to the second (a notification's click):
    /// the sheet closes, and Send pressed on it afterwards sends nothing anywhere.
    @Test func theLocationSheetClosesWhenTheWindowMovesAndSendsNothing() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        open.scene.prompts.holds = true
        let composer = try #require(window.pane.composer)
        window.shareLocation(from: composer)
        await open.scene.settle { open.scene.prompts.held.contains { $0.isOpen } }
        let sheet = try #require(open.scene.prompts.held.last)

        // Act
        window.navigate(to: .room(open.account.key, .room(open.rooms[1]), via: []))
        await open.scene.settle { window.shownFacts?.room == open.rooms[1] }
        let openAfterMove = sheet.isOpen
        sheet.answer(.confirmed)
        _ = await open.scene.rest()
        let counted = window.statistics.locationsSent
        let sent = Self.locationsSent(in: open)
        await open.close()

        // Assert
        #expect(!openAfterMove, "the sheet stayed over the other conversation")
        #expect(counted == 0)
        #expect(sent.isEmpty, "\(sent)")
    }

    /// Location chosen in the thread card's message box: the sheet says the position goes to the thread in the
    /// conversation, and while it shows the person closes the card, so the window shows the same conversation's main
    /// timeline. Send puts the position into the thread it was started in, never into the main timeline the window shows
    /// by then (the placement is the one taken when Location was chosen).
    @Test func aLocationStartedInAThreadGoesIntoThatThreadWhateverTheWindowShowsBySend() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let root = ThreadComposerCompositionTests.root
        let open = try await OpenWindow.launch(rooms: 1, extra: ThreadComposerCompositionTests.thread(in: room), location: Self.here) { scene, account in
            let replies = [ThreadLiveReply(event: ThreadComposerCompositionTests.reply, root: root)]
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive(replies, batch: batch, in: &txn)
            }
        }
        await open.waitUntilOwned()
        try await open.showHeader(of: room)
        let window = open.window
        window.openThread(root, in: TimelineKey(account: open.account.key, room: room, thread: .main))
        await open.scene.settle { window.threadCard.composer != nil && window.split.isRightCardShown }
        let composer = try #require(window.threadCard.composer)
        open.scene.prompts.holds = true
        window.shareLocation(from: composer)
        await open.scene.settle { open.scene.prompts.held.contains { $0.isOpen } }
        let sheet = try #require(open.scene.prompts.held.last)
        let preview = open.scene.prompts.locationPreviews.last

        // Act
        window.closeThread()
        await open.scene.settle { window.threadCard.composer == nil }
        let stillOpen = sheet.isOpen
        sheet.answer(.confirmed)
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: room) { $0.content["msgtype"] == "m.location" }
        let relation = ThreadComposerCompositionTests.relation(of: sent)
        await open.close()

        // Assert
        #expect(preview?.inThread == true)
        #expect(preview?.title == L10n.locationConfirmTitleThread(conversation: "Room 0"), "\(String(describing: preview?.title))")
        #expect(stillOpen, "the sheet closed although the window still shows its conversation")
        #expect(sent?.thread == .thread(root: root), "\(String(describing: sent?.thread))")
        #expect(relation?["rel_type"] == "m.thread")
        #expect(relation?["event_id"] == .string(root.rawValue))
    }

    /// The second lock behind the close: an answer that reaches a question about the first conversation after the
    /// window moved to the second does nothing, even from a prompt that did not close (an answer already on its way, a
    /// sheet AppKit still held). One answered before the move acts: the control that the guard, not the prompt, refused.
    @Test func anAnswerArrivingAfterTheWindowMovedActsOnNothing() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let heard = AnswersHeard()
        for _ in 0..<2 {
            window.ask(about: open.rooms[0], of: open.account.key) { (answer: @escaping @MainActor (Int) -> Void) in
                heard.deliver.append(answer)
                return ShownPrompt(takeDown: {})
            } answer: { heard.acted.append($0) }
        }
        heard.deliver[0](1)

        // Act
        try await open.showHeader(of: open.rooms[1])
        heard.deliver[1](2)
        await open.close()

        // Assert
        #expect(heard.acted == [1], "\(heard.acted)")
    }

    /// A message's Delete asked in the first conversation closes when the window moves to the second, and its
    /// confirmation pressed afterwards redacts nothing.
    @Test func aMessagesDeleteQuestionClosesWhenTheWindowMoves() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        open.scene.prompts.holds = true
        let event = try EventId("$m0-0:fabric.test")
        window.deleteEvent(event, in: open.timelineKey)
        await open.scene.settle { open.scene.prompts.held.contains { $0.isOpen } }
        let sheet = try #require(open.scene.prompts.held.last)

        // Act
        try await open.showHeader(of: open.rooms[1])
        let openAfterMove = sheet.isOpen
        sheet.answer(.confirmed)
        _ = await open.scene.rest()
        await open.commandsSettled()
        let redactions = open.rooms.map { open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\($0.rawValue)/redact/").count }
        await open.close()

        // Assert
        #expect(!openAfterMove, "the Delete question stayed over the other conversation")
        #expect(redactions == [0, 0], "\(redactions)")
    }
}

/// What `anAnswerArrivingAfterTheWindowMovedActsOnNothing` handed out and heard.
@MainActor
final class AnswersHeard {
    /// The answer closures of the questions asked, in order.
    var deliver: [@MainActor (Int) -> Void] = []
    /// The answers that acted.
    var acted: [Int] = []
}

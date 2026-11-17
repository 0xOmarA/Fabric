import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A question about one conversation belongs to it (once-and-order audit 5, T-9, grade A): Location's sheet names the
/// conversation the position goes to; a position read after the window moved to another conversation shows nothing; the
/// sheet showing when the window moves closes and sends nothing; the same holds for a message's Delete. Every check reads
/// what reached the server.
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
        await open.scene.settle { window.header.content?.conversation == open.rooms[1].rawValue }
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

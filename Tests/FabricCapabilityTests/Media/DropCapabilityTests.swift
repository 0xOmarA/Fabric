import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// Files dropped on a conversation through the app as it ships (Slack's drag to upload): Alice's app composed from its
/// composition root, Bob a nio client of the same server. A file dragged from Finder onto the transcript, or an image
/// dragged out of another application onto the message box, is sent as Add › Files… sends it, and tuwunel holds the
/// event; in a room whose power levels refuse Alice's messages the drop is refused and nothing reaches tuwunel.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DropCapabilityTests {
    /// Alice drags a text file from Finder onto the conversation and presses Return: tuwunel holds her `m.file` with the
    /// file's name, its text type and its size, and nio downloads it byte for byte.
    @Test func fileDroppedOnTheConversationReachesTuwunelAsAFile() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Drops", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let file = try MediaCapabilityTests.write(FilesCapabilityTests.notes, named: "dropped.txt")
            let drag = ScriptedDrag(files: [file])
            defer { drag.release() }

            // Act
            let taken = try await app.drop(drag, on: .conversation)
            try await app.pressReturn()
            try await app.settle("Alice's file placed in her timeline") {
                (try? app.shownMedia().contains { $0.sender == alice.userID }) == true
            }

            // Assert
            let files = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            #expect(taken)
            #expect(files.map(\.sender) == [alice.userID])
            #expect(files.map(\.content["msgtype"]) == ["m.file"])
            #expect(files.map(\.content["filename"]) == ["dropped.txt"])
            #expect(files.map(\.content["info.mimetype"]) == ["text/plain"])
            #expect(files.map { $0.content.integer("info.size") } == [Int64(FilesCapabilityTests.notes.count)])
            let url = try #require(files.first?.content["url"])
            #expect(try await bob.fetchMedia(url) == FilesCapabilityTests.notes)
        }
    }

    /// An image dragged out of another application (PNG data, no file) onto the message box is sent as an `m.image` of
    /// the picture's size, which nio downloads.
    @Test func imageDroppedOnTheMessageBoxReachesTuwunelAsAnImage() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Drops", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let drag = ScriptedDrag(image: MediaCapabilityTests.picture, type: .png)
            defer { drag.release() }

            // Act
            let taken = try await app.drop(drag, on: .messageBox)
            try await app.pressReturn()
            try await app.settle("Alice's image placed in her timeline") {
                (try? app.shownMedia().contains { $0.sender == alice.userID }) == true
            }

            // Assert
            let images = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            #expect(taken)
            #expect(images.map(\.sender) == [alice.userID])
            #expect(images.map(\.content["msgtype"]) == ["m.image"])
            #expect(images.map(\.content["info.mimetype"]) == ["image/png"])
            #expect(images.map { $0.content.integer("info.w") } == [3])
            #expect(images.map { $0.content.integer("info.h") } == [2])
            let url = try #require(images.first?.content["url"])
            #expect(MediaCapabilityTests.pixels(of: try await bob.fetchMedia(url)) == PixelSize(width: 3, height: 2))
        }
    }

    /// Bob raises the level of `m.room.message` above Alice's: once her app has read the power levels, a file she drops
    /// is refused, the highlight says so, no chip appears, and tuwunel holds no message of hers.
    @Test func dropInARoomThatRefusesAlicesMessagesSendsNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Announcements", members: [alice])
            try await scenario.server.setEventLevel(of: "m.room.message", to: 100, in: room, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let surface = try app.window.pane.composerSurface
            try await app.settle("the room's power levels read") { surface.dropAcceptance == .refused(.cannotSend) }
            let file = try MediaCapabilityTests.write(FilesCapabilityTests.notes, named: "refused.txt")
            let drag = ScriptedDrag(files: [file])
            defer { drag.release() }

            // Act
            let taken = try await app.drop(drag, on: .conversation)
            let chips = try app.window.pane.composer?.attachments ?? []
            try await app.pressReturn()

            // Assert
            let sent = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.room.message" && $0.sender == alice.userID }
            #expect(!taken)
            #expect(chips.isEmpty)
            #expect(sent.isEmpty)
        }
    }
}

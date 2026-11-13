import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Files through the app as it ships (PLAN W15.2; trace row CAP-media, files): Alice's app composed from its composition
/// root, and Bob a nio client of the same server with nio's media commands. Each test names its capability first: a file
/// Alice sends from the composer's Add › Files…, and a file Bob sent that Alice opens.
///
/// A file is compared byte for byte: what nio downloads of Alice's upload, and what Alice's app fetched of Bob's.
///
/// Breakage (recorded 2026-11-09): with the composer's file sends unwired (`MainWindowController.sendFiles` sends none
/// of its files) the send test fails before Alice's file is placed; with the account's media helper unwired from the
/// composition root (`AccountHelpers.run()` no longer runs `media.run`) the open test fails before Quick Look opens.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesCapabilityTests {
    /// A short text file's bytes.
    static let notes = Data("Fabric capability notes\nsecond line, with a tab\there\n".utf8)

    /// Alice chooses a text file from the composer's Add › Files… and presses Return: tuwunel holds her `m.file` with the
    /// file's name, its text type and its size, nio receives the same event and downloads the file byte for byte, and her
    /// own timeline shows the file row under that event.
    @Test(arguments: HomeserverKind.allCases) func filesSendFromTheAddMenuReachesNioByteForByte(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let file = try MediaCapabilityTests.write(Self.notes, named: "notes.txt")

            // Act
            try await app.attach([file], photos: false)
            try await app.pressReturn()
            try await app.settle("Alice's file placed in her timeline") {
                (try? app.shownMedia().contains { $0.sender == alice.userID }) == true
            }

            // Assert
            let files = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            let received = try await bob.roomEvents(in: room).filter { $0.type == "m.room.message" }
            let shown = try app.shownMedia().filter { $0.sender == alice.userID }
            #expect(files.map(\.sender) == [alice.userID])
            #expect(files.map(\.content["msgtype"]) == ["m.file"])
            #expect(files.map(\.content["filename"]) == ["notes.txt"])
            #expect(files.map(\.content["info.mimetype"]) == ["text/plain"])
            #expect(files.map { $0.content.integer("info.size") } == [Int64(Self.notes.count)])
            #expect(received.map(\.event) == files.map(\.event))
            #expect(shown.map(\.event) == files.map(\.event))
            #expect(shown.map(\.kind) == [.file])
            let url = try #require(files.first?.content["url"])
            #expect(try await bob.fetchMedia(url) == Self.notes)
        }
    }

    /// Bob uploads a text file from nio and sends it as an `m.file`: Alice's open timeline shows Bob's file row with its
    /// name and URI, and her double click opens it in Quick Look from the file her app downloaded through the
    /// authenticated media endpoint, byte for byte what Bob uploaded.
    @Test(arguments: HomeserverKind.allCases) func filesOpenOfNiosFileDownloadsItAndShowsItInQuickLook(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let url = try await bob.uploadMedia(at: try MediaCapabilityTests.write(Self.notes, named: "report.txt"), contentType: "text/plain")

            // Act
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.file", name: "report.txt", url: url, mimeType: "text/plain", size: Int64(Self.notes.count)), to: room)
            try await app.settle("Bob's file in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }
            try await app.openMedia(sent)
            let viewing = try app.session.viewing
            try await app.settle("the file open in Quick Look") { viewing.quickLookWindows == 1 }

            // Assert
            let shown = try app.shownMedia().filter { $0.sender == bob.user }
            let media = try #require(url.split(separator: "/").last.map(String.init))
            let downloads = try await app.listener.finishedLog { $0.method == "GET" && $0.path.contains("/media/download/") && $0.path.hasSuffix(media) }
            #expect(shown == [ShownMedia(event: sent, sender: bob.user, kind: .file, name: "report.txt", url: url)])
            #expect(downloads.map(\.status) == [200])
            #expect(downloads.allSatisfy { $0.accessToken != nil })
            #expect(app.recorder?.isVisible(.mediaViewer) == true)
            #expect(!app.cachedFiles(holding: Self.notes).isEmpty)
        }
    }
}

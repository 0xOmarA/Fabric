import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Save to File… through the app as it ships (DESIGN.md C42): Bob, a nio client, sends Alice a file; Alice chooses Save
/// to File… on its row, and the save panel (the app's file chooser, answered by the test, never a real panel) offers the
/// file's name. The bytes written where she chose are compared with what Bob uploaded, and the listener shows the original
/// came through the authenticated media endpoint.
///
/// Breakage (recorded 2026-11-13): without the row's Save to File…, the tests stop at "Save to File… is not offered".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SaveMediaCapabilityTests {
    /// A plain file: Save to File… offers "report.txt" and writes Bob's bytes where Alice chose, fetched with her token.
    @Test func saveToFileWritesNiosFileWhereChosen() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let notes = FilesCapabilityTests.notes
            let url = try await bob.uploadMedia(at: try MediaCapabilityTests.write(notes, named: "report.txt"), contentType: "text/plain")
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.file", name: "report.txt", url: url, mimeType: "text/plain", size: Int64(notes.count)), to: room)
            try await app.settle("Bob's file in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }
            let destination = try TestScratch.newFolder(named: "saved").appending(path: "kept.txt", directoryHint: .notDirectory)
            app.files.destination = destination

            // Act
            try await app.perform(.saveToFile, on: sent)
            try await app.settle("the file saved") { FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) }

            // Assert
            let media = try #require(url.split(separator: "/").last.map(String.init))
            let downloads = try await app.listener.finishedLog { $0.method == "GET" && $0.path.contains("/media/download/") && $0.path.hasSuffix(media) }
            #expect(app.files.suggestedNames == ["report.txt"])
            #expect(try Data(contentsOf: destination) == notes)
            #expect(downloads.map(\.status) == [200])
            #expect(downloads.allSatisfy { $0.accessToken != nil })
            #expect(app.prompts.informations.isEmpty)
        }
    }

    /// An encrypted file: what is written is the plaintext Bob encrypted, never the ciphertext tuwunel stores.
    @Test func saveToFileWritesTheDecryptedFileOfAnEncryptedRoom() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(
                prefix: "bob", extensions: CapabilityServer.mediaExtensions + CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)
            let notes = FilesCapabilityTests.notes
            let attachment = try await bob.uploadEncryptedMedia(at: try MediaCapabilityTests.write(notes, named: "secret.txt"))
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.file", name: "secret.txt", file: attachment, mimeType: "text/plain", size: Int64(notes.count)),
                to: room)
            try await app.settle("Bob's encrypted file in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }
            let destination = try TestScratch.newFolder(named: "saved").appending(path: "secret.txt", directoryHint: .notDirectory)
            app.files.destination = destination

            // Act
            try await app.perform(.saveToFile, on: sent)
            try await app.settle("the file saved") { FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) }

            // Assert
            #expect(app.files.suggestedNames == ["secret.txt"])
            #expect(try Data(contentsOf: destination) == notes)
            #expect(app.prompts.informations.isEmpty)
        }
    }

    /// Cancel in the save panel: nothing is fetched and nothing is written.
    @Test func cancelledSaveFetchesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let notes = FilesCapabilityTests.notes
            let url = try await bob.uploadMedia(at: try MediaCapabilityTests.write(notes, named: "report.txt"), contentType: "text/plain")
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.file", name: "report.txt", url: url, mimeType: "text/plain", size: Int64(notes.count)), to: room)
            try await app.settle("Bob's file in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }

            // Act
            try await app.perform(.saveToFile, on: sent)
            try await app.settle("the app at rest") { true }

            // Assert
            let media = try #require(url.split(separator: "/").last.map(String.init))
            let downloads = try await app.listener.finishedLog { $0.method == "GET" && $0.path.contains("/media/download/") && $0.path.hasSuffix(media) }
            #expect(app.files.suggestedNames == ["report.txt"])
            #expect(downloads.isEmpty)
            #expect(app.cachedFiles(holding: notes).isEmpty)
        }
    }
}

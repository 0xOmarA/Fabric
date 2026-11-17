import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Files in an encrypted room through the app as it ships (PLAN W15.2; trace row CAP-media, encrypted attachments): a
/// direct conversation is encrypted by default, so the common file goes up as an encrypted attachment (spec "Sending
/// encrypted attachments": the ciphertext is uploaded, and the event's `file` carries its URI, the AES-CTR key, the IV
/// and the ciphertext's SHA-256). Alice's app is composed from its composition root, and Bob is a nio client with nio's
/// media commands in a room he created with encryption on. Bob publishes a cross-signing identity and signs his device
/// before Alice signs in, as a client with cross-signing does: Fabric shares room keys only with devices their owner
/// cross-signed (its default sharing policy), and a plain nio device gets an `m.unverified` withheld notice.
///
/// What Alice sends is read where Bob sees it: tuwunel serves only the Megolm envelope, nio decrypts the event and then
/// the file with its own attachment code, which checks the hash first. What Bob sends is read where Alice sees it: the
/// file Quick Look shows is the plaintext in a `0600` file of the process's temporary area, never in the media cache,
/// and it is deleted when the Quick Look window closes (ES 1.5.6).
///
/// Breakage (recorded 2026-11-10): with an encrypted room's media message naming its ciphertext as a plain `url`
/// without the `file` (`MediaContent.complete`), the send test fails on the missing `file`; with the temporary area
/// creating its files `0644` (`TemporaryPlaintextArea.create()`), the open test fails on the file's mode.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EncryptedFilesCapabilityTests {
    /// Alice chooses a text file from the composer's Add › Files… in the encrypted room and presses Return: tuwunel
    /// serves her message only as a Megolm envelope; nio decrypts it into her `m.file` with the file's name and size and
    /// a version 2 `file` (an AES-CTR key, an IV and a SHA-256) instead of a `url`; the server holds ciphertext, and nio
    /// decrypts the download into the file byte for byte. Her own timeline shows the file row under the event.
    @Test func filesSendInAnEncryptedRoomCarriesItsKeyAndNioDecryptsIt() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(
                prefix: "bob", extensions: CapabilityServer.mediaExtensions + CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let file = try MediaCapabilityTests.write(FilesCapabilityTests.notes, named: "notes.txt")

            // Act
            try await app.attach([file], photos: false)
            try await app.pressReturn()
            try await app.settle("Alice's encrypted file placed in her timeline") {
                (try? app.shownMedia().contains { $0.sender == alice.userID }) == true
            }

            // Assert
            let fromAlice = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let atTuwunel = fromAlice.filter { $0.type == "m.room.encrypted" }
            let atNio = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type == "m.room.message" }
            let shown = try app.shownMedia().filter { $0.sender == alice.userID }
            let attachment = try #require(atNio.first.flatMap { CapabilityEncryptedFile($0.content) })
            #expect(fromAlice.filter { $0.type == "m.room.message" }.isEmpty)
            #expect(atTuwunel.map { $0.content["algorithm"] } == ["m.megolm.v1.aes-sha2"])
            #expect(atNio.map(\.decrypted) == [true])
            #expect(atNio.map(\.event) == atTuwunel.map(\.event))
            #expect(atNio.map(\.content["msgtype"]) == ["m.file"])
            #expect(atNio.map(\.content["filename"]) == ["notes.txt"])
            #expect(atNio.map { $0.content.integer("info.size") } == [Int64(FilesCapabilityTests.notes.count)])
            #expect(atNio.map(\.content["url"]) == [nil])
            #expect(atNio.map(\.content["file.v"]) == ["v2"])
            #expect(atNio.map(\.content["file.key.alg"]) == ["A256CTR"])
            #expect(atNio.map(\.content["file.key.kty"]) == ["oct"])
            #expect(shown.map(\.event) == atTuwunel.map(\.event))
            #expect(shown.map(\.kind) == [.file])
            #expect(try await bob.fetchMedia(attachment.url) != FilesCapabilityTests.notes)
            #expect(try await bob.fetchMedia(attachment) == FilesCapabilityTests.notes)
        }
    }

    /// Bob encrypts a text file with nio's attachment code, uploads the ciphertext and sends it as an `m.file` in the
    /// encrypted room: Alice's timeline shows his file row; her double click opens it in Quick Look from the plaintext
    /// her app decrypted into a `0600` file named as sent, alone in a `0700` folder inside its temporary area's `0700`
    /// folder named for the process, byte for byte what Bob encrypted, while no file of the media cache holds the
    /// plaintext; closing the Quick Look window deletes the file and its folder.
    @Test func filesOpenOfNiosEncryptedFileDecryptsItIntoAPrivateFileQuickLookReleases() async throws {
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

            // Act
            try await app.openMedia(sent)
            let viewing = try app.session.viewing
            try await app.settle("the file open in Quick Look") { viewing.quickLookWindows == 1 }
            let viewer = try #require(viewing.quickLookShown.first)
            let shown = try #require(viewer.shownURL)
            let folder = shown.deletingLastPathComponent()
            let fileMode = try FileManager.default.attributesOfItem(atPath: shown.path(percentEncoded: false))[.posixPermissions] as? Int
            let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path(percentEncoded: false))[.posixPermissions] as? Int
            let plaintext = try Data(contentsOf: shown)
            let cached = app.cachedFiles(holding: notes)
            await app.act { viewer.window?.close() }
            try await app.settle("the Quick Look window closed") { viewing.quickLookWindows == 0 }

            // Assert
            let shownRows = try app.shownMedia().filter { $0.sender == bob.user }
            let media = try #require(attachment.url.split(separator: "/").last.map(String.init))
            let downloads = try await app.listener.finishedLog { $0.method == "GET" && $0.path.contains("/media/download/") && $0.path.hasSuffix(media) }
            #expect(shownRows.map(\.event) == [sent])
            #expect(shownRows.map(\.kind) == [.file])
            #expect(shownRows.map(\.name) == ["secret.txt"])
            #expect(!downloads.isEmpty)
            #expect(downloads.allSatisfy { $0.status == 200 && $0.accessToken != nil })
            #expect(plaintext == notes)
            #expect(fileMode == 0o600)
            #expect(folderMode == 0o700)
            #expect(shown.lastPathComponent == "secret.txt")
            #expect(folder.deletingLastPathComponent().lastPathComponent == "\(ProcessInfo.processInfo.processIdentifier)")
            #expect(folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Fabric")
            #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
            #expect(cached.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: shown.path(percentEncoded: false)))
        }
    }
}

import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What an encrypted conversation leaves on the Mac's disk (DC 2.4: decrypted payloads, outgoing content, search text,
/// drafts and the previews of rooms that are encrypted or of unknown encryption are sealed; message text is never on
/// disk as plain search tokens): every byte of every file under the app's data root (each account's store with its
/// write-ahead log, the window's, agent's and registry's stores, `Caches/`) is read as it lies, and the run's own words
/// are looked for in it, while the app still runs with everything written.
///
/// In Bob's encrypted room he sends a message and a file, Alice sends one, edits it, finds Bob's through search (so the
/// index holds it) and leaves a draft; in a plain room Bob sends one more. Each text holds a word made for this run.
/// The plain room's word must be found, which proves the scan read the stores (an unencrypted room's events are kept as
/// the server sent them); no word of the encrypted room may be.
///
/// Breakage (third test-strength audit, A10): `PreviewSealing` keeping an encrypted room's preview plain, the search
/// index and its query switched to plain terms, or any new table that keeps decrypted text in clear; anyone with the
/// disk reads what the person believed was sealed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TextAtRestCapabilityTests {
    @Test func noWordOfAnEncryptedConversationLiesInClearInTheAppsFiles() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let words = RunWords()
            let bob = try await scenario.server.counterpart(
                prefix: "bob", extensions: CapabilityServer.mediaExtensions + CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let secret = try await bob.createRoom(named: "Sealed", encryption: .encrypted, members: [alice])
            let plain = try await bob.createRoom(named: "Open", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(secret)

            // Act
            let received = try await bob.sendText("\(words.received) \(words.searched)", to: secret)
            let notes = Data("\(words.fileText)\n".utf8)
            let attachment = try await bob.uploadEncryptedMedia(at: try MediaCapabilityTests.write(notes, named: "\(words.fileName).txt"))
            let file = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.file", name: "\(words.fileName).txt", file: attachment, mimeType: "text/plain", size: Int64(notes.count)),
                to: secret)
            try await app.settle("Bob's message and file in Alice's timeline") {
                (try? app.shownMessages().contains { $0.event == received }) == true && (try? app.shownMedia().contains { $0.event == file }) == true
            }
            try await app.send(words.sent)
            try await app.settle("Alice's message in her timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == words.sent }) == true
            }
            let own = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            try await app.perform(.edit, on: own)
            try await app.settle("the edit field in the message's row") { (try? app.window.pane.inlineEditor) != nil }
            try await app.saveEdit(words.edited)
            try await app.settle("the edited text in Alice's row") {
                (try? app.shownMessages().contains { $0.event == own && $0.text == words.edited }) == true
            }
            try await app.searchMessages(for: words.searched)
            try await app.settle("Bob's message among the results") { (try? app.searchResults().contains { $0.record.event == received }) == true }
            try await app.open(secret)
            try await app.type(words.draft)
            let shownPlain = try await bob.sendText(words.plain, to: plain)
            try await app.open(plain)
            try await app.settle("Bob's plain message in Alice's timeline") { (try? app.shownMessages().contains { $0.event == shownPlain }) == true }
            let scan = try Self.scan(app.mac.root, for: words.all)

            // Assert
            #expect(scan.files > 0)
            #expect(scan.found[words.plain]?.isEmpty == false, "the plain room's word was found in no file: \(scan.files) files read")
            for word in words.sealed {
                #expect(scan.found[word] ?? [] == [], "\(word) in clear in \(scan.found[word] ?? [])")
            }
        }
    }

    /// Every regular file under `root`, read whole, and for each of `words` the files whose bytes hold its UTF-8 text.
    static func scan(_ root: URL, for words: [String]) throws -> (files: Int, found: [String: [String]]) {
        let manager = FileManager.default
        guard let walk = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return (0, [:])
        }
        var files = 0
        var found: [String: [String]] = [:]
        for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let bytes = try Data(contentsOf: url)
            files += 1
            for word in words where bytes.range(of: Data(word.utf8)) != nil {
                found[word, default: []].append(String(url.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count)))
            }
        }
        return (files, found)
    }
}

/// The words made for one run, none of which appears anywhere else.
struct RunWords {
    /// Bob's message in the encrypted room.
    let received = Self.word("recv")
    /// The second word of that message, which Alice searches for.
    let searched = Self.word("find")
    /// The text of Bob's file.
    let fileText = Self.word("filetext")
    /// The name of Bob's file.
    let fileName = Self.word("filename")
    /// Alice's message.
    let sent = Self.word("sent")
    /// Alice's edit of it.
    let edited = Self.word("edit")
    /// Alice's draft.
    let draft = Self.word("draft")
    /// Bob's message in the plain room.
    let plain = Self.word("plain")

    /// The encrypted room's words but the one Alice typed as a search: her query is her own words, not the room's.
    var sealed: [String] { [received, fileText, fileName, sent, edited, draft] }
    /// Every word looked for.
    var all: [String] { sealed + [plain] }

    /// `kind` and 24 hexadecimal digits of a new UUID.
    private static func word(_ kind: String) -> String {
        "zq\(kind)" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24)
    }
}

import CryptoKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A connected program reads an attachment (agent access 9, 7.6, 15.4) through the app and the agent as they ship, on
/// tuwunel and on Synapse: the official MCP Python SDK reaches the agent through the shipped relay pump, Alice approves
/// it Read Only in Settings › Agents, and Bob is a nio client that encrypts the picture with nio's own attachment code.
///
/// What a person relies on: the program gets the bytes Bob sent and nothing else; the link it was given works only for
/// it (another approved program's read of the same link is refused); the picture is decrypted only to answer the read
/// and no decrypted copy is left in Fabric's folders; a file over 4 MiB is refused with its size said plainly; the
/// activity log lists the read with the file's name and size; and reading changes nothing at the server.
///
/// Breakage (recorded 2026-11-16): with `read_messages` giving no `uri` (the handle not issued), the first test fails at
/// its first read; with `MediaReads.opening` accepting the first account's tokens whatever the handle opens to, the
/// second program's read answers the picture and the test fails on its refusal.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentMediaReadCapabilityTests {
    /// Bob sends an encrypted 300,007-byte picture into an encrypted conversation: the Read Only program's
    /// `read_messages` names it with a `fabric://media/` link, its type, size and name, and a `resource_link` block; reading
    /// the link answers a blob byte for byte nio's plaintext (equal SHA-256) with the picture's type; a second approved
    /// program's read of the same link is refused as not its own, and its own `read_messages` gives it a link of its
    /// own; no file under the Mac's Fabric folders holds the plaintext; the activity log lists the read as
    /// "Read “photo.png” (300 KB)"; Bob's conversation holds no message of Alice's.
    @Test(arguments: HomeserverKind.allCases) func aProgramReadsAnEncryptedPictureAndAnotherProgramCannotUseItsLink(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(
                prefix: "bob", extensions: CapabilityServer.mediaExtensions + CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Photos", encryption: .encrypted, members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)
            let picture = Data((0..<300_007).map { UInt8(truncatingIfNeeded: (UInt64($0) &* 0x9E37_79B9_7F4A_7C15) >> 29) })
            let attachment = try await bob.uploadEncryptedMedia(at: try MediaCapabilityTests.write(picture, named: "photo.png"))
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.image", name: "photo.png", file: attachment, mimeType: "image/png", size: Int64(picture.count)),
                to: room)
            try await app.settle("Bob's picture in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }
            let first = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(first, readAndSend: false)
            let second = try await scenario.connectClient(to: agent, as: "capability-other")
            try await app.approve(second, readAndSend: false)

            // Act
            let page = try await first.peer.callTool("read_messages", arguments: ["conversation": .string(room.rawValue)])
            let message = try #require(try page.member("structured").member("messages").elements().first { try $0.decode(EventId.self, at: "id") == sent })
            let media = try message.member("media")
            let uri = try media.decode(String.self, at: "uri")
            let links = try page.member("content").elements().filter { (try? $0.decode(String.self, at: "type")) == "resource_link" }
            let read = try await first.peer.readResourceAnswer(uri)
            let refused = try await second.peer.readResourceAnswer(uri)
            let own = try await second.peer.callTool("read_messages", arguments: ["conversation": .string(room.rawValue)])
            let ownURI = try own.member("structured").member("messages").elements().first { try $0.decode(EventId.self, at: "id") == sent }?
                .member("media").decode(String.self, at: "uri")
            let ownRead = try await second.peer.readResourceAnswer(try #require(ownURI))
            let inClear = Self.files(under: app.mac.root, holding: picture)
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            await app.act { agents.perform(.showActivity(id)) }
            try await app.settle("the media read listed") {
                agents.facts.activity?.entries.contains { $0.action.contains("photo.png") } == true
            }
            let entry = try #require(agents.facts.activity?.entries.first { $0.action.contains("photo.png") })
            let fromAlice = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID }

            // Assert
            #expect(uri.hasPrefix("fabric://media/m1."))
            #expect(try media.decode(String.self, at: "mime_type") == "image/png")
            #expect(try media.decode(Int64.self, at: "size_bytes") == Int64(picture.count))
            #expect(try media.decode(String.self, at: "name") == "photo.png")
            #expect(try links.map { try $0.decode(String.self, at: "uri") } == [uri])
            #expect(try links.map { try $0.decode(String.self, at: "name") } == ["Attachment"])
            let blob = try #require(try read.member("contents").elements().first)
            #expect(try blob.decode(Int.self, at: "bytes") == picture.count)
            #expect(try blob.decode(String.self, at: "sha256") == Self.digest(picture))
            #expect(try blob.decode(String.self, at: "mimeType") == "image/png")
            #expect(try refused.member("error").member("data").decode(String.self, at: "code") == "cursor_invalid")
            #expect((try? refused.member("contents")) == nil)
            #expect(ownURI != uri)
            #expect(try ownRead.member("contents").elements().first?.decode(String.self, at: "sha256") == Self.digest(picture))
            #expect(inClear.isEmpty, "\(inClear)")
            #expect(entry.action.filter { !"\u{2068}\u{2069}".contains($0) } == "Read “photo.png” (\(Self.size(picture.count)))")
            #expect(entry.conversation == "Photos")
            #expect(entry.result == AgentActivityWords.result(.succeeded, count: 1))
            #expect(fromAlice.filter { $0.type == "m.room.message" || $0.type == "m.room.encrypted" }.isEmpty)
        }
    }

    /// Bob sends a 4 MiB and one byte file in the clear: `read_messages` names it with its size, and reading its link is
    /// refused as too large, the error saying the file's size and the 4 MiB limit, with nothing read.
    @Test(arguments: HomeserverKind.allCases) func aFileOverFourMebibytesIsRefusedWithItsSize(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let size = 4 * 1_024 * 1_024 + 1
            let large = Data(repeating: 0x5A, count: size)
            let url = try await bob.uploadMedia(at: try MediaCapabilityTests.write(large, named: "big.bin"), contentType: "application/octet-stream")
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.file", name: "big.bin", url: url, mimeType: "application/octet-stream", size: Int64(size)), to: room)
            try await app.settle("Bob's file in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: false)
            let page = try await client.call("read_messages", ["conversation": .string(room.rawValue)]).content
            let media = try #require(try page.member("messages").elements().first { try $0.decode(EventId.self, at: "id") == sent }).member("media")

            // Act
            let answer = try await client.peer.readResourceAnswer(try media.decode(String.self, at: "uri"))

            // Assert
            let error = try answer.member("error")
            #expect(try media.decode(Int64.self, at: "size_bytes") == Int64(size))
            #expect(try error.member("data").decode(String.self, at: "code") == "too_large")
            #expect(try error.member("data").decode(Int64.self, at: "size_bytes") == Int64(size))
            #expect(try error.member("data").decode(Int64.self, at: "limit_bytes") == 4 * 1_024 * 1_024)
            #expect(try error.decode(String.self, at: "message").contains("\(size) bytes"))
        }
    }

    /// The regular files under `root` that hold `bytes`' middle 64 bytes anywhere in them.
    static func files(under root: URL, holding bytes: Data) -> [String] {
        let middle = bytes.count / 2
        let needle = bytes.subdata(in: middle..<(middle + 64))
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        return walk.compactMap { $0 as? URL }.filter { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                && (try? Data(contentsOf: url, options: .alwaysMapped))?.range(of: needle) != nil
        }.map { $0.path(percentEncoded: false) }
    }

    /// The lower-case hex SHA-256 of `data`.
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { byte in byte < 16 ? "0" + String(byte, radix: 16) : String(byte, radix: 16) }.joined()
    }

    /// How the activity log writes `bytes`.
    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

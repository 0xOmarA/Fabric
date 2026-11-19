import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A message whose file went up unencrypted before the press, sent once turning encryption on has landed, against tuwunel
/// with Bob's nio (DC 9.4; the lead's decision of 2026-11-17): its event is encrypted and carries an encrypted upload of
/// the file, with the file's key inside the event, and no event names the upload made before the press. That first
/// upload cannot be taken back: it reached the server while the room was unencrypted.
@Suite(.scratchDirectory)
struct EncryptionChangeUploadTests {
    /// The file's upload is held by the proxy while Alice turns encryption on; once released, the change runs at once
    /// (never behind the message), lands, and the message goes encrypted with its file uploaded again as ciphertext.
    @Test func aFileUploadedBeforeTurnOnGoesAsAnEncryptedUploadOnceTheChangeLands() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.mediaPeer("bob")
            let room = try await fixture.createRoom(name: "Turned on", invite: [bob.account.userID])
            try await bob.join(room)
            let scratch = try TestScratch.newFolder(named: "media")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let original = MediaCases.file(size: 40_000, marker: "UPLOADED-BEFORE-THE-PRESS")
            let staged = try MediaCases.stage(original, mimeType: "application/pdf", into: owner.staging, scratch: scratch)
            let send = try MediaCases.send(staged, msgtype: "m.file", name: "notes.pdf", in: room)
            let turnOn = SetStateCommand(
                room: room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""),
                content: JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2")]))
            let proxy = fixture.net.proxy
            _ = try await proxy.addRule(ProxyMatch(method: .put, path: "^/_matrix/media/v3/upload/"), .hold(name: "upload", until: .release), times: 1)

            // Act
            try await owner.running { _ in
                try await owner.submit(send)
                try await owner.until("the file's first upload is held", sending: send.transaction) {
                    try await proxy.awaitPending(.holdsNamed("upload"), .atLeast(1))
                } reached: {
                    let pending = try await proxy.pending()
                    return pending.holds.contains("upload") ? pending : nil
                }
                _ = try await owner.submit(turnOn, lane: .independent)
                _ = try await proxy.release(name: "upload")
                try await owner.waitForSent(send.transaction, "the file is sent once the change landed")
            }
            await owner.release()
            let uploads = try await proxy.log().filter { $0.method == "PUT" && $0.path.hasPrefix("/_matrix/media/v3/upload/") }.map(\.path)
            let first = try #require(uploads.first.map(Self.mxc))
            let sent = try await fixture.history(of: room).filter { $0.sender == fixture.alice && ["m.room.encrypted", "m.room.message"].contains($0.type) }
            try await bob.syncOnce()
            let contents = try await bob.contents(in: room)
            let message = try #require(contents.first { Self.string("msgtype", of: $0) == "m.file" })
            let file = Self.member("file", of: message)
            let fileURL = Self.string("url", of: file) ?? ""
            let served = try await fixture.download(try MxcUri(fileURL))
            let opened = try await bob.fetch(fileURL, file: file)
            await bob.stop()

            // Assert
            #expect(sent.map(\.type) == ["m.room.encrypted"], "the message went encrypted: \(sent.map(\.type))")
            #expect(Self.string("url", of: message) == nil, "the event names no unencrypted file")
            #expect(Self.member("key", of: file) != nil, "the file's key is inside the event")
            #expect(fileURL != first, "the event names the encrypted upload, not the one made before the press")
            #expect(served != original, "the file the event names is ciphertext at the server")
            #expect(opened == MediaCases.digest(original), "nio opens it to the original")
            #expect(!contents.contains { "\($0)".contains(first) }, "no event names the first upload")
            #expect(Set(uploads).count == 2)
        }
    }

    /// The `mxc://` URI of an upload path `/_matrix/media/v3/upload/{server}/{mediaId}`.
    static func mxc(_ path: String) -> String {
        "mxc://" + path.dropFirst("/_matrix/media/v3/upload/".count)
    }

    /// One member of an object value.
    static func member(_ key: JSONKey, of value: JSONValue?) -> JSONValue? {
        guard case .some(.object(let object)) = value else {
            return nil
        }
        return object[key]
    }

    /// One string member of an object value.
    static func string(_ key: JSONKey, of value: JSONValue?) -> String? {
        guard case .some(.string(let text)) = member(key, of: value) else {
            return nil
        }
        return text
    }
}

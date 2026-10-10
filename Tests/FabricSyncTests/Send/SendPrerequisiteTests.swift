import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A send's prerequisites and staged media over a scripted homeserver (DC 12.4, 12.5, 16): the encryption state
/// fetched when the store does not know it, the refusal of a room the user left, the direct upload of a server
/// without `create`, and the staged files kept for the media repository and swept once nothing refers to them.
@Suite(.scratchDirectory)
struct SendPrerequisiteTests {
    /// A room whose encryption state the store never saw is read from the state endpoint first; its 404 confirms the
    /// room unencrypted and the message goes out in clear (C86: unknown never means plaintext by itself).
    @Test func unknownEncryptionIsFetchedBeforeThePlaintextSend() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = try RoomId("!unseen:example.org")
        try await harness.write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: SendHarness.me).applyOwnMembership(.joined, room: room, in: &txn)
        }
        let send = SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("hi"))
        let before = try await harness.read { snapshot throws(StoreFailure) in try RoomFacts(account: SendHarness.me).encryption(of: room, in: snapshot) }
        try await harness.submit(send)

        // Act
        try await harness.runEngine(until: "the send is recorded") { !harness.server.puts.isEmpty }
        let after = try await harness.read { snapshot throws(StoreFailure) in try RoomFacts(account: SendHarness.me).encryption(of: room, in: snapshot) }

        // Assert
        #expect(before == .unknown)
        guard case .unencrypted(let confirmation) = after else {
            Issue.record("the room's encryption is not confirmed: \(after)")
            return
        }
        #expect(confirmation.evidence == .stateEndpoint404)
        #expect(harness.server.puts.map(\.eventType) == ["m.room.message"])
    }

    /// A send into a room the user left fails with the reason shown on its row; nothing reaches the server.
    @Test func sendIntoALeftRoomFailsWithoutARequest() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: SendHarness.me).applyOwnMembership(.left, room: SendHarness.room, in: &txn)
        }
        let send = try SendHarness.text("too late")
        try await harness.submit(send)

        // Act
        try await harness.runEngine(until: "the send fails") {
            guard case .found(let record) = try await harness.outgoing(send.transaction), case .failed = record.phase else {
                return false
            }
            return true
        }
        let row = try await harness.outgoing(send.transaction)

        // Assert
        guard case .found(let record) = row else {
            Issue.record("the row is gone")
            return
        }
        #expect(record.phase == .failed(.notJoined))
        #expect(harness.server.puts.isEmpty)
    }

    /// A sent file's staged ciphertext is kept for the media repository under the URI it was uploaded to, with its
    /// key; once the repository imported it the copy is deleted, and the URI no longer answers.
    @Test func sentFileStaysStagedUntilTheRepositoryImportsIt() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let staged = try Self.stage(Data("a picture".utf8), into: harness.staging)
        let send = try Self.media(staged)
        try await harness.submit(send)
        try await harness.runEngine(until: "the picture is recorded") { !harness.server.puts.isEmpty }
        let uri = try #require(try Self.url(of: harness.server.puts.first))
        let records = OutgoingMediaRecords(readers: harness.readers, staging: harness.staging)

        // Act
        let before = await records.stagedFile(for: uri)
        await records.markImported(uri)
        let after = await records.stagedFile(for: uri)

        // Assert
        guard case .known(let kept) = before else {
            Issue.record("the staged file is not kept: \(before)")
            return
        }
        #expect(kept == staged)
        guard case .confirmedAbsent = after else {
            Issue.record("the imported file still answers: \(after)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: staged.url(in: harness.staging).path(percentEncoded: false)))
    }

    /// The sweep deletes old staged files nothing refers to, and keeps a file a queued send refers to and a file too
    /// recent to judge (its command may still be on its way).
    @Test func sweepDeletesOnlyOldUnreferencedStagedFiles() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let queued = try Self.stage(Data("queued".utf8), into: harness.staging)
        let orphan = try Self.stage(Data("orphan".utf8), into: harness.staging)
        let fresh = try Self.stage(Data("fresh".utf8), into: harness.staging)
        try await harness.submit(try Self.media(queued))
        let old = Date(timeIntervalSince1970: 1_000_000)
        for file in [queued, orphan] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.url(in: harness.staging).path(percentEncoded: false))
        }

        // Act
        let deleted = try await StagedMediaSweep(readers: harness.readers, staging: harness.staging)
            .sweep(minimumAge: .seconds(3_600), now: Date(timeIntervalSince1970: 2_000_000))
        let left = try FileManager.default.contentsOfDirectory(atPath: harness.staging.path(percentEncoded: false)).filter { $0 != "spill" }.sorted()

        // Assert
        #expect(deleted == [orphan.name])
        #expect(left == [queued.name, fresh.name].sorted())
    }

    /// A server that does not recognise `POST /media/v1/create` gets `POST /media/v3/upload` instead (ES 1.3.8):
    /// one direct upload per part, no `PUT` to a created ID, and the event references exactly the URIs the server
    /// allocated, the file's as `url` and the thumbnail's as `info.thumbnail_url`.
    @Test func unrecognizedMediaCreateFallsBackToDirectUploadPerPart() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuseMediaCreation()
        let file = try Self.stage(Data("a picture".utf8), into: harness.staging)
        let thumbnail = try Self.stage(Data("a small picture".utf8), into: harness.staging)
        let send = try Self.media(file, thumbnail: thumbnail)
        try await harness.submit(send)

        // Act
        try await harness.runEngine(until: "the picture is recorded") { !harness.server.puts.isEmpty }
        let body = try JSONDocument.parse(try #require(harness.server.puts.first).body).root
        let url = try body.decode(String.self, at: "url")
        let thumbnailURL = try body.member("info").decode(String.self, at: "thumbnail_url")

        // Assert
        let uploads = harness.server.uploads
        #expect(uploads.map(\.method) == [.direct, .direct])
        #expect(uploads.map(\.uri.rawValue) == [thumbnailURL, url])
        #expect(harness.server.mediaCreations == 1)
    }

    /// Stages `plaintext` as ciphertext under a random name.
    private static func stage(_ plaintext: Data, into staging: URL) throws -> StagedUpload {
        var sink = MemoryAttachmentSink()
        let source = try TestScratch.newFolder(named: "source").appending(path: "file", directoryHint: .notDirectory)
        try plaintext.write(to: source)
        let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: source), into: &sink)
        let name = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        try Data(sink.bytes).write(to: staging.appending(path: name, directoryHint: .notDirectory))
        return try StagedUpload(name: name, size: Int64(plaintext.count), mimeType: "image/png", encryption: encryption)
    }

    /// A media message of `file` into the harness's room.
    private static func media(_ file: StagedUpload, thumbnail: StagedUpload? = nil) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.image"), JSONObject.Member(key: "body", value: "p.png")]),
            kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: thumbnail)))
    }

    /// The `url` of a served `PUT`'s body.
    private static func url(of put: ServedPut?) throws -> MxcUri? {
        guard let put, let text = try JSONDocument.parse(put.body).root.decodeIfPresent(String.self, at: "url") else {
            return nil
        }
        return try MxcUri(text)
    }
}

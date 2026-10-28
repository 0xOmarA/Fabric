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

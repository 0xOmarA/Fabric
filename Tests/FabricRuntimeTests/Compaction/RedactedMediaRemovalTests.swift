import FabricAPI
import FabricCore
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A deleted picture's files leave this Mac's media cache when the deletion is applied (ES 1.5.3 "Redactions evict";
/// the lead's order of 2026-11-17): the transaction that applies the deletion marks the picture's URI and its
/// thumbnail's (`RedactedMedia`), and the owner's `media.redactedRemoval` job, which runs in the background part too,
/// removes every cache file of each, read from the cache folder on disk.
@Suite(.scratchDirectory)
struct RedactedMediaRemovalTests {
    /// The room.
    static let room = try! RoomId("!pictures:example.org")
    /// The picture.
    static let picture = try! MxcUri("mxc://example.org/picture")
    /// Its thumbnail, a content URI of its own.
    static let thumbnail = try! MxcUri("mxc://example.org/thumbnail")
    /// Another message's picture, which stays.
    static let other = try! MxcUri("mxc://example.org/other")

    /// Deleting a picture message removes the cache files of the picture and of its thumbnail, every variant and the
    /// partial downloads, and leaves another picture's files; the marks are drained, and the job runs in the background
    /// part's drain as in the app's. Fails if the thumbnail is not marked, if the job is left to the app, or if the files
    /// stay until a gallery lists the deletion.
    @Test func aDeletedPicturesFilesAndThumbnailsLeaveTheCache() async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "redacted-media")
        try await store.join(Self.room)
        try await store.syncBatches(
            [
                TestEvent(
                    id: "$picture", sender: CompactionStore.alice, type: "m.room.message",
                    content: #"{"msgtype":"m.image","body":"p.png","url":"\#(Self.picture.rawValue)","info":{"thumbnail_url":"\#(Self.thumbnail.rawValue)"}}"#,
                    timestamp: 1_700_000_100_000),
                TestEvent(
                    id: "$other", sender: CompactionStore.alice, type: "m.room.message",
                    content: #"{"msgtype":"m.image","body":"o.png","url":"\#(Self.other.rawValue)"}"#, timestamp: 1_700_000_100_001),
            ], prefix: "m", in: Self.room)
        let cache = try TestScratch.newFolder(named: "media-cache")
        let removed = Self.fill(cache, with: [Self.picture, Self.thumbnail])
        let kept = Self.fill(cache, with: [Self.other])
        try await RemovalLeavesTheDiskTests.delete(["$picture"], in: store, room: Self.room)
        let job = RedactedMediaRemovalJob(cacheFolder: cache)

        // Act
        let plan = try await store.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let marks) = plan else {
            Issue.record("no marks for the deleted picture")
            await store.release()
            return
        }
        let output = try await job.compute(marks)
        let outcome = try await store.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
        let next = try await store.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        let left = Set((try? FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false))) ?? [])
        await store.release()

        // Assert
        #expect(Set(marks.compactMap(RedactedMedia.uri(of:))) == [Self.picture, Self.thumbnail])
        #expect(outcome == .progressed(processed: 2))
        #expect(left == kept, "left: \(left.subtracting(kept).sorted()), gone: \(kept.subtracting(left).sorted())")
        #expect(removed.isDisjoint(with: left))
        #expect(output.files == removed.count)
        if case .drained = next {} else {
            Issue.record("marks left after the chunk")
        }
        #expect(RedactedMediaRemovalJob.drainPolicy.admits(.agent))
        #expect(RedactedMediaRemovalJob.drainPolicy.admits(.app))
    }

    /// An encrypted picture's URIs are read from its file objects (`file.url`, `info.thumbnail_file.url`) and an edit's
    /// replacement from `m.new_content`, each once.
    @Test func theURIsOfEncryptedFilesAndOfAnEditsReplacementAreRead() throws {
        // Arrange
        let raw = Array(
            #"""
            {"type":"m.room.message","content":{"msgtype":"m.image","body":"p","file":{"url":"mxc://example.org/enc"},
            "info":{"thumbnail_file":{"url":"mxc://example.org/encthumb"}},
            "m.new_content":{"msgtype":"m.image","body":"q","url":"mxc://example.org/new","info":{"thumbnail_url":"mxc://example.org/enc"}}}}
            """#.utf8)

        // Act
        let uris = RedactedMedia.uris(ofEvent: raw, type: "m.room.message")
        let none = RedactedMedia.uris(ofEvent: raw, type: "m.reaction")

        // Assert
        #expect(uris.map(\.rawValue) == ["mxc://example.org/enc", "mxc://example.org/encthumb", "mxc://example.org/new"])
        #expect(none.isEmpty)
    }

    /// Writes every cache file of `uris` into `folder`, with a partial download and its resume record each; returns the
    /// names written.
    static func fill(_ folder: URL, with uris: [MxcUri]) -> Set<String> {
        var names: Set<String> = []
        for uri in uris {
            for name in MediaCacheFiles.names(of: uri) {
                for file in [name, ".\(name).download", ".\(name).download-resume"] {
                    FileManager.default.createFile(atPath: folder.appending(path: file).path(percentEncoded: false), contents: Data("x".utf8))
                    names.insert(file)
                }
            }
        }
        return names
    }
}

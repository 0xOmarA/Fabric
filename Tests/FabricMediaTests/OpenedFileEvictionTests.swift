import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// A plain file handed to a viewer or a save keeps its bytes while the cache evicts its entry (ES 1.5.3, 1.5.4): the
/// viewer gets its own name for the bytes, which it closes.
struct OpenedFileEvictionTests {
    /// The cache evicts an opened file's entry: the opened file still reads every byte, and closing it deletes it.
    @Test
    func openedPlainFileOutlivesItsCacheEntry() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("report")
            harness.transfers.answer(RepositoryHarness.downloadPath("report"), with: .bytes(Data("the whole report".utf8)))
            let key = try MediaResourceKey(source: .plain(uri), variant: .original)
            let subscription = await harness.repository.subscribe(
                MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automatic), for: MediaConsumer())
            let states = harness.record(subscription)
            await harness.time.settle()
            guard case .ready(.file(let media)) = states.latest else {
                Issue.record("the file was not cached: \(String(describing: states.latest))")
                return
            }
            let opened = try await harness.repository.open(media)

            // Act
            try await harness.cache.remove(key.digest)
            let cacheFileGone = !FileManager.default.fileExists(atPath: media.file.url.path(percentEncoded: false))
            let read = try Data(contentsOf: try #require(Self.url(of: opened)))
            opened.close()

            // Assert
            #expect(cacheFileGone)
            #expect(read == Data("the whole report".utf8))
            #expect(harness.plaintextLeftovers().isEmpty)
            await harness.repository.release(subscription)
        }
    }

    /// The file of an opened plaintext.
    static func url(of plaintext: Plaintext) -> URL? {
        switch plaintext {
        case .cacheFile(let url): url
        case .temporary(let file): file.url
        case .memory: nil
        }
    }
}

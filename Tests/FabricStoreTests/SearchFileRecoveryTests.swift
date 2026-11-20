import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// How recovery chooses between closed copies of the search file after an interrupted key change.
@Suite(.scratchDirectory)
struct SearchFileRecoveryTests {
    /// Fails if a reversed generation comparison keeps the older file when both encrypted copies are complete.
    @Test func settlingClosedFilesChoosesTheNewerGeneration() throws {
        // Arrange
        let files = try SealedSearchFolder.make("settle-newest")
        let current = SealedKeys.key(generation: 1)
        let next = SealedKeys.key(account: 9, generation: 2)
        let source = try files.open(key: current)
        defer { SealedPageVFS.forget(file: files.search) }
        try SealedSearchFolder.createSchema(on: source)
        try SealedSearchFolder.insert(0 ..< 3, on: source)
        let pending = files.folder.appending(path: "search.sqlite.next")
        try SearchFileKeyChange.build(from: source, next: pending, key: next)
        try source.execute("DETACH search")
        source.close()
        let pendingBytes = try Data(contentsOf: pending)
        try #require(SearchFileKeyChange.key(of: files.search, among: [current, next])?.generation == 1)
        try #require(SearchFileKeyChange.key(of: pending, among: [current, next])?.generation == 2)

        // Act
        let settled = try SearchFileKeyChange.settle(current: files.search, next: pending, candidates: [current, next])

        // Assert
        guard case .file(let chosen) = settled else {
            Issue.record("Recovery found no winner among two complete files")
            return
        }
        #expect(chosen.generation == 2)
        #expect(try Data(contentsOf: files.search) == pendingBytes)
        #expect(!FileManager.default.fileExists(atPath: pending.path(percentEncoded: false)))
    }
}

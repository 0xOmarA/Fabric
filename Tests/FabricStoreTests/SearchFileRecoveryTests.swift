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
        let pending = files.folder.appending(path: "search.sqlite.next")
        defer {
            source.close()
            SealedPageVFS.forget(file: files.search)
            SealedPageVFS.forget(file: files.store)
            SealedPageVFS.forget(file: pending)
        }
        try SealedSearchFolder.createSchema(on: source)
        try SealedSearchFolder.insert(0 ..< 3, on: source)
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

    /// Fails if an older or equal-generation staging file replaces the intact current file.
    @Test(arguments: [UInt32(1), UInt32(2)])
    func aStagedFileMustBeStrictlyNewerThanTheCurrentFile(_ stagedGeneration: UInt32) throws {
        // Arrange
        let current = SealedKeys.key(generation: 2)
        let next = SealedKeys.key(account: 9, generation: stagedGeneration)
        let files = try Self.closedCopy("settle-current", key: current)
        let pending = try Self.stageCopy(beside: files, key: next)
        let currentBytes = try Data(contentsOf: files.search)

        // Act
        let settled = try SearchFileKeyChange.settle(current: files.search, next: pending, candidates: [next, current])

        // Assert
        guard case .file(let chosen) = settled else {
            Issue.record("Recovery discarded a usable current file")
            return
        }
        #expect(chosen.generation == 2)
        #expect(try Data(contentsOf: files.search) == currentBytes)
        #expect(!FileManager.default.fileExists(atPath: pending.path(percentEncoded: false)))
    }

    /// Fails if recovery compares the only readable staging file against a default generation it cannot beat.
    @Test func theOnlyReadableStagedFileIsPromoted() throws {
        // Arrange
        let unreadable = SealedKeys.key(account: 7)
        let next = SealedKeys.key(account: 9, generation: 2)
        let files = try Self.closedCopy("settle-unreadable-current", key: unreadable)
        let pending = try Self.stageCopy(beside: files, key: next)
        let pendingBytes = try Data(contentsOf: pending)

        // Act
        let settled = try SearchFileKeyChange.settle(current: files.search, next: pending, candidates: [next])

        // Assert
        guard case .file(let chosen) = settled else {
            Issue.record("Recovery discarded the only file that opens")
            return
        }
        #expect(chosen.generation == 2)
        #expect(try Data(contentsOf: files.search) == pendingBytes)
        #expect(!FileManager.default.fileExists(atPath: pending.path(percentEncoded: false)))
    }

    /// Fails if recovery promotes a staging file while its WAL or shared-memory file remains.
    @Test(arguments: ["-wal", "-shm"])
    func aStagedCopyWithSidecarsCannotBePromoted(_ suffix: String) throws {
        // Arrange
        let current = SealedKeys.key()
        let next = SealedKeys.key(account: 9, generation: 2)
        let files = try Self.closedCopy("settle-open", key: current)
        let pending = try Self.stageCopy(beside: files, key: next)
        let currentBytes = try Data(contentsOf: files.search)
        let sidecar = URL(filePath: pending.path(percentEncoded: false) + suffix)
        try Data().write(to: sidecar)

        // Act
        let settled = try SearchFileKeyChange.settle(current: files.search, next: pending, candidates: [next, current])

        // Assert
        guard case .file(let chosen) = settled else {
            Issue.record("Recovery did not keep the current file")
            return
        }
        #expect(chosen.generation == 1)
        #expect(try Data(contentsOf: files.search) == currentBytes)
        #expect(!FileManager.default.fileExists(atPath: pending.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: sidecar.path(percentEncoded: false)))
    }

    /// Fails if recovery invents a key for two unreadable files, removes the current file, or leaves the rejected staging files.
    @Test func neitherReadableFileLeavesTheCurrentBytesAndDiscardsStaging() throws {
        // Arrange
        let current = SealedKeys.key(account: 7)
        let next = SealedKeys.key(account: 9, generation: 2)
        let files = try Self.closedCopy("settle-neither", key: current)
        let pending = try Self.stageCopy(beside: files, key: next)
        let currentBytes = try Data(contentsOf: files.search)
        let staging = ["-wal", "-shm", "-journal"].map { URL(filePath: pending.path(percentEncoded: false) + $0) }
        for file in staging {
            try Data().write(to: file)
        }

        // Act
        let settled = try SearchFileKeyChange.settle(
            current: files.search, next: pending, candidates: [SealedKeys.key(account: 4, generation: 3)])

        // Assert
        if case .file = settled {
            Issue.record("Recovery returned a key that opened neither file")
        }
        #expect(try Data(contentsOf: files.search) == currentBytes)
        #expect(([pending] + staging).allSatisfy { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }

    /// Fails if building a complete staging file leaves its key registered after the backup connection closes.
    @Test func closingTheStagingCopyForgetsItsTemporaryRegistration() throws {
        // Arrange
        let files = try SealedSearchFolder.make("settle-release")
        let source = try files.open(key: SealedKeys.key())
        let pending = files.folder.appending(path: "search.sqlite.next")
        let next = SealedKeys.key(account: 9, generation: 2)
        defer {
            source.close()
            SealedPageVFS.forget(file: files.search)
            SealedPageVFS.forget(file: files.store)
            SealedPageVFS.forget(file: pending)
        }
        try SealedSearchFolder.createSchema(on: source)
        try SealedSearchFolder.insert(0 ..< 3, on: source)

        // Act
        try SearchFileKeyChange.build(from: source, next: pending, key: next)

        // Assert
        #expect(SearchFileKeyChange.key(of: pending, among: [next])?.generation == 2)
        #expect(SealedPageVFS.work(file: pending) == nil)
        #expect(SealedPageVFS.work(file: files.search) != nil)
    }

    /// An independently sealed and closed file, with no live registration.
    private static func closedCopy(_ name: String, key: PageKey) throws -> SealedSearchFolder {
        let files = try SealedSearchFolder.make(name)
        let writer = try files.open(key: key)
        defer {
            writer.close()
            SealedPageVFS.forget(file: files.search)
            SealedPageVFS.forget(file: files.store)
        }
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 3, on: writer)
        return files
    }

    /// Places an independently sealed closed copy at the staging name in the same folder.
    private static func stageCopy(beside files: SealedSearchFolder, key: PageKey) throws -> URL {
        let copy = try closedCopy("settle-staging", key: key)
        let pending = files.folder.appending(path: "search.sqlite.next")
        try FileManager.default.moveItem(at: copy.search, to: pending)
        return pending
    }
}

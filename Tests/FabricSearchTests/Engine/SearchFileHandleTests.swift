import CryptoKit
import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The owner's handle on the search file (`SearchFileHandle`): one replacement for everyone who met the same damage,
/// and every observer told of the new file. The replacement itself (`SearchFileOpening.replace`) is
/// `SearchFileOpeningTests`'; here it is a counting stand-in.
@Suite(.scratchDirectory)
struct SearchFileHandleTests {
    /// A file of `generation` over `readers` (never attached here: the handle only carries it).
    private static func file(_ generation: UInt32, readers: ReaderPool) -> SearchFileHandle.File {
        SearchFileHandle.File(
            attachment: SearchFileAttachment(
                file: URL(filePath: "/nonexistent/search.sqlite"), key: PageKey(key: SymmetricKey(size: .bits256), generation: generation),
                sealedBefore: 0),
            identity: SearchFileIdentity(generation: generation, salt: SearchFileSalt.random()), readers: readers)
    }

    /// The writer and the reader meet the same damaged page at once and both ask for a replacement naming the file
    /// they saw: the file is replaced once, both get the new file, each observer hears of it once, and a later request
    /// naming the old file replaces nothing and gets the new one. Fails if each request replaced the file (the second
    /// would throw away the first's new file and the move would start twice), or if an observer were not told.
    @Test func aDamagedFileIsReplacedOnceForEveryoneWhoMetIt() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let readers = store.readers
        let first = Self.file(1, readers: readers)
        let renewals = Mutex<UInt32>(0)
        let handle = SearchFileHandle(
            file: first, connect: { _, _ throws(StoreFailure) in throw .io(code: 1) },
            renew: { _ in
                let generation = renewals.withLock { count in
                    count += 1
                    return count + 1
                }
                return Self.file(generation, readers: readers)
            })
        let heard = Mutex<[UInt32]>([])
        handle.onReplace { file in heard.withLock { $0.append(file.identity.generation) } }
        handle.onReplace { file in heard.withLock { $0.append(file.identity.generation) } }

        // Act
        async let byTheWriter = handle.replace(first.identity, because: .damaged)
        async let byTheReader = handle.replace(first.identity, because: .damaged)
        let (writers, readersFile) = try await (byTheWriter, byTheReader)
        let late = try await handle.replace(first.identity, because: .damaged)
        await store.close()

        // Assert
        #expect(renewals.withLock { $0 } == 1)
        #expect(writers.identity.generation == 2)
        #expect(readersFile.identity == writers.identity)
        #expect(late.identity == writers.identity)
        #expect(handle.file.identity == writers.identity)
        #expect(heard.withLock { $0 } == [2, 2])
    }

    /// A replacement that fails leaves the file as it was, is no longer running, and lets the next request try again.
    /// Fails if a failed replacement stayed recorded as running (every later request would wait on it for ever; the
    /// test then stops before making one).
    @Test func aFailedReplacementCanBeTriedAgain() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let readers = store.readers
        let first = Self.file(1, readers: readers)
        let attempts = Mutex(0)
        let handle = SearchFileHandle(
            file: first, connect: { _, _ throws(StoreFailure) in throw .io(code: 1) },
            renew: { _ in
                let attempt = attempts.withLock { count in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    throw StoreFailure.io(code: 28)
                }
                return Self.file(2, readers: readers)
            })

        // Act
        let failed = await #expect(throws: StoreFailure.self) { try await handle.replace(first.identity, because: .damaged) }
        let kept = handle.file.identity
        let stuck = handle.isReplacing
        var second: SearchFileHandle.File?
        if !stuck {
            second = try await handle.replace(first.identity, because: .damaged)
        }
        await store.close()

        // Assert
        #expect(failed == .io(code: 28))
        #expect(kept == first.identity)
        #expect(!stuck)
        #expect(second?.identity.generation == 2)
        #expect(attempts.withLock { $0 } == 2)
    }
}

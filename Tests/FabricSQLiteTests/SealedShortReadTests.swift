import CryptoKit
import Foundation
import SQLite3
import Testing

@testable import FabricSQLite

/// DC 2.8.7, at the layer itself: how `SealedFile` answers a read of the database file against the file's size, through
/// a stand-in for the file below, so the rule does not depend on which statement makes SQLite read past the end.
struct SealedShortReadTests {
    /// The key of the pages.
    static let key = PageKey(key: SymmetricKey(data: [UInt8](repeating: 3, count: 32)), generation: 1)

    /// A file of two sealed pages (page 1 in the sealed layout, page 2 zeros), `size` bytes of it on disk, read at
    /// `offset` for `count` bytes, through a fresh registration: the bytes, the code, and whether the file is closed.
    static func read(size: Int, offset: Int64, count: Int) -> (bytes: [UInt8], code: Int32, closed: Bool) {
        let file = SealedFile(path: "/nowhere/search.sqlite", key: key, sealedBefore: 0, budget: .standard)
        let cipher = PageCipher(key: key)
        var first = [UInt8](repeating: 0, count: 4096)
        first[16] = 0x10
        first[20] = 28
        let pages = [first, [UInt8](repeating: 0, count: 4096)].enumerated().flatMap { index, page in
            cipher.seal(page, role: .database, number: UInt32(index + 1))?.page ?? []
        }
        let disk = Array(pages.prefix(size))
        let base = BaseFile(
            read: { at, length in
                var bytes = [UInt8](repeating: 0, count: length)
                let start = Int(at)
                let available = max(0, min(length, disk.count - start))
                if available > 0 {
                    bytes.replaceSubrange(0 ..< available, with: disk[start ..< start + available])
                }
                return BaseRead(bytes: bytes, code: available == length ? SQLITE_OK : SQLITE_IOERR | (2 << 8))
            },
            size: { Int64(disk.count) })
        let answer = file.read(role: .database, offset: offset, count: count, base: base)
        return (answer.bytes, answer.code, file.refusesChanges)
    }

    /// A page wholly past the end of a non-empty file reads as zeros with `SQLITE_IOERR_SHORT_READ` and leaves the file
    /// open to changes, as SQLite reads such a page from any file; a page within the file opens. Fails on a layer that
    /// takes every short read for a truncation (deliberate mistake 11, the rule of 47d19af206).
    @Test func aPageWhollyPastTheEndReadsAsZeros() {
        // Arrange
        let shortRead = SQLITE_IOERR | (2 << 8)

        // Act
        let past = Self.read(size: 4096, offset: 4096, count: 4096)
        let within = Self.read(size: 8192, offset: 4096, count: 4096)

        // Assert
        #expect(past.code == shortRead)
        #expect(past.bytes == [UInt8](repeating: 0, count: 4096))
        #expect(!past.closed)
        #expect(within.code == SQLITE_OK)
        #expect(!within.closed)
    }

    /// A page only partly on disk (the file cut inside it) is `SQLITE_IOERR_DATA` and closes the file to changes, never
    /// zeros. Fails on a layer that reads a torn page as zeros (deliberate mistake 10).
    @Test func aPagePartlyPastTheEndIsADataError() {
        // Arrange
        let dataError = SQLITE_IOERR | (32 << 8)

        // Act
        let torn = Self.read(size: 6000, offset: 4096, count: 4096)

        // Assert
        #expect(torn.code == dataError)
        #expect(torn.closed)
    }
}

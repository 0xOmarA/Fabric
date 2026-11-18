import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A received history bundle's key kept like every other secret (A4, EI 1.30): the `EncryptedFile` that opens a file of
/// room keys is sealed in `pending_bundle.file`, opened only into the bundle read for its import, discarded once the bundle
/// is imported or expired, and a clear one a store before `e2ee` version 14 wrote is sealed by the owner. Each test reads
/// the column raw, as anyone with a copy of the disk could, for the key's bytes.
@Suite(.scratchDirectory)
struct HistoryBundleSealingTests {
    /// A bundle's `EncryptedFile`, its JWK `k` marked so a raw read can look for it.
    static let file = Array(
        #"{"v":"v2","url":"mxc://fabric.test/bundle","key":{"kty":"oct","alg":"A256CTR","ext":true,"key_ops":["encrypt","decrypt"],"k":"BUNDLEKEYSECRETk0123456789abcdef"},"iv":"AAAAAAAAAAAAAAAAAAAAAA","hashes":{"sha256":"aGFzaA"}}"#
            .utf8)
    /// The key's text as hex, for `instr` over the raw column.
    static let keyHex = Array("BUNDLEKEYSECRETk0123456789abcdef".utf8).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()

    /// A stored bundle's file holds no byte of the key on disk, and reads back whole for its import.
    @Test func aStoredBundleFileIsSealedAndOpensForItsImport() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let (room, inviter) = try await Self.intern(bound)

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try PendingBundleStore.store(room: room, inviter: inviter, file: Self.file, receivedAt: ServerInstant(milliseconds: 1), in: &txn)
        }
        let read = try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try PendingBundleStore.bundle(room: room, inviter: inviter, in: txn)
        }

        // Assert
        #expect(try Self.keyOnDisk(bound) == 0)
        #expect(try Self.form(bound) == 2)
        #expect(read?.file == .held(Self.file))
        #expect(read?.state == .stored)
    }

    /// A bundle imported and one expired keep their state and lose their file, key included, in the same transaction.
    @Test func importedAndExpiredBundlesDiscardTheirKey() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let (room, inviter) = try await Self.intern(bound)
        let carol = try UserId("@carol:fabric.test")
        let other = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try txn.intern(carol) }.value
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            for sender in [inviter, other] {
                try PendingBundleStore.store(room: room, inviter: sender, file: Self.file, receivedAt: ServerInstant(milliseconds: 1), in: &txn)
                try PendingBundleStore.setState(.importing, room: room, inviter: sender, in: &txn)
            }
        }

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try PendingBundleStore.setState(.imported, room: room, inviter: inviter, in: &txn)
            try PendingBundleStore.setState(.expired, room: room, inviter: other, in: &txn)
        }
        let read = try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            [try PendingBundleStore.bundle(room: room, inviter: inviter, in: txn), try PendingBundleStore.bundle(room: room, inviter: other, in: txn)]
        }

        // Assert
        let path = bound.fixture.store.paths.store
        #expect(try RawFile.integer("SELECT count(*) FROM pending_bundle WHERE length(file) = 0 AND file_form = 3", on: path) == 2)
        #expect(read.map { $0?.file } == [.discarded, .discarded])
        #expect(read.map { $0?.state } == [.imported, .expired])
    }

    /// A row a store before version 14 wrote, its file in clear, reads as held; `sealClearFiles` seals it, after which the
    /// key is no longer on disk and the bundle reads the same; a second pass finds nothing.
    @Test func aClearFileFromBeforeVersionFourteenIsSealedAndReadsTheSame() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let (room, inviter) = try await Self.intern(bound)
        let path = bound.fixture.store.paths.store
        let fileHex = Self.file.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        try RawFile.execute(
            "INSERT INTO pending_bundle (room_nid, inviter_nid, file, received_at, state, file_form) VALUES (\(room.value), \(inviter.value), x'\(fileHex)', 1, 1, 1)",
            on: path)
        let before = try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try PendingBundleStore.bundle(room: room, inviter: inviter, in: txn)?.file
        }
        let clearOnDisk = try Self.keyOnDisk(bound)

        // Act
        let sealed = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try PendingBundleStore.sealClearFiles(in: &txn) }.value
        let again = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try PendingBundleStore.sealClearFiles(in: &txn) }.value
        let after = try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try PendingBundleStore.bundle(room: room, inviter: inviter, in: txn)?.file
        }

        // Assert
        #expect(clearOnDisk > 0)
        #expect(before == .held(Self.file))
        #expect(sealed == 1)
        #expect(again == 0)
        #expect(try Self.keyOnDisk(bound) == 0)
        #expect(try Self.form(bound) == 2)
        #expect(after == .held(Self.file))
    }

    /// What is on disk once the owner sealed a clear file a store before version 14 kept: after the store's next
    /// checkpoint, no byte of the key is left anywhere in the store's files, the database's free space and its write-ahead
    /// log included, as anyone with a copy of the disk would look for it.
    @Test func noByteOfASealedClearKeyIsLeftInTheStoreFiles() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let (room, inviter) = try await Self.intern(bound)
        let path = bound.fixture.store.paths.store
        let fileHex = Self.file.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        try RawFile.execute(
            "INSERT INTO pending_bundle (room_nid, inviter_nid, file, received_at, state, file_form) VALUES (\(room.value), \(inviter.value), x'\(fileHex)', 1, 1, 1)",
            on: path)
        try RawFile.execute("PRAGMA wal_checkpoint(TRUNCATE)", on: path)
        let before = try Self.keyCopies(in: path)

        // Act
        _ = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try PendingBundleStore.sealClearFiles(in: &txn) }
        try RawFile.execute("PRAGMA wal_checkpoint(TRUNCATE)", on: path)
        let after = try Self.keyCopies(in: path)

        // Assert
        #expect(before > 0)
        #expect(after == 0, "\(after) copies of the key are left in the store's files")
    }

    /// How many times the key's bytes appear in the store file at `path` and its write-ahead log, read raw.
    static func keyCopies(in path: URL) throws -> Int {
        let key = Array("BUNDLEKEYSECRETk0123456789abcdef".utf8)
        var copies = 0
        for file in [path, URL(filePath: path.path(percentEncoded: false) + "-wal")] {
            guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
                continue
            }
            let bytes = [UInt8](data)
            var index = 0
            while index + key.count <= bytes.count {
                if bytes[index] == key[0], Array(bytes[index..<index + key.count]) == key {
                    copies += 1
                }
                index += 1
            }
        }
        return copies
    }

    /// The room and inviter of the bundle, interned.
    static func intern(_ bound: BoundStore) async throws -> (RoomNid, UserNid) {
        let room = try RoomId("!history:fabric.test")
        let alice = try UserId("@alice:fabric.test")
        return try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in (try txn.intern(room), try txn.intern(alice)) }.value
    }

    /// Where the key's bytes start in the first row's raw `file`, 0 when they are not there.
    static func keyOnDisk(_ bound: BoundStore) throws -> Int64 {
        try RawFile.integer("SELECT instr(file, x'\(keyHex)') FROM pending_bundle LIMIT 1", on: bound.fixture.store.paths.store)
    }

    /// The first row's `file_form`.
    static func form(_ bound: BoundStore) throws -> Int64 {
        try RawFile.integer("SELECT file_form FROM pending_bundle LIMIT 1", on: bound.fixture.store.paths.store)
    }
}

import FabricCore
@testable import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What a released writer leaves behind while read-only connections of its process stay open on the store (backbone
/// 3.2, 3.4): the read-write descriptor SQLite parks for the closed writer connection, which `lsof` lists beside the
/// readers, and no way to write the store. Every path a process that released its lease can still reach refuses to
/// write (the released writer, the compaction checkpointer and a connection opened under the released lease's grant),
/// the store's database file and log stay byte-identical, the readers go on reading, and the parked descriptor closes
/// with the process's last connection on the store.
@Suite(.scratchDirectory)
struct ReleasedWriterTests {
    @Test func releasedWriterBesideOpenReadersLeavesAParkedDescriptorThroughWhichNothingWrites() async throws {
        // Arrange
        let world = try StoreFixture.fresh()
        let writer = try await world.writer(checkpoints: .manual)
        try await writer.insertProbe(label: "before the release")
        var readers: ReaderPool? = try world.readers(connections: 2)
        let readBefore = try await readers?.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }.value
        let file = world.store.paths.store
        let whileOwning = try HeldDescriptors.held(on: file)
        let logWhileOwning = try HeldDescriptors.held(onLogOf: file)
        let compaction = WALCheckpointer(writer: writer, profile: .host)

        // Act
        await writer.release()
        let released = try HeldDescriptors.held(on: file)
        let logReleased = try HeldDescriptors.held(onLogOf: file)
        let bytesReleased = try FileBytes.databaseDigests(file)
        let fencedWrite = await Self.failure { try await writer.insertProbe(label: "after the release") }
        let truncate = await Self.failure { _ = try await compaction.truncate() }
        let staleOpen = Self.openFailure { () throws(StoreFailure) in
            _ = try ConnectionOpener(kind: .accountStore, profile: .host).open(file, as: .writer(writer.grant))
        }
        let readAfter = try await readers?.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }.value
        let bytesAfterAttempts = try FileBytes.databaseDigests(file)
        readers = nil
        let afterTheReaders = try HeldDescriptors.held(on: file)

        // Assert
        #expect(whileOwning.writable == 1, "the writer: \(whileOwning)")
        #expect(logWhileOwning.writable == 1, "the writer's log: \(logWhileOwning)")
        #expect(released.writable == 1, "the parked descriptor beside the readers: \(released)")
        #expect(released.readOnly == 2)
        #expect(logReleased.writable == 0, "no writer connection is left: \(logReleased)")
        #expect(fencedWrite == .fenced(expected: writer.generation, found: writer.generation))
        #expect(truncate == .constraint(ConstraintName(kind: .storeInvariant, detail: "a read-write connection without the grant to write the file")))
        #expect(staleOpen == .constraint(ConstraintName(kind: .storeInvariant, detail: "a read-write connection without the grant to write the file")))
        #expect(bytesAfterAttempts == bytesReleased)
        #expect(readBefore == ["before the release"])
        #expect(readAfter == ["before the release"])
        #expect(afterTheReaders.modes.isEmpty, "the parked descriptor closes with the last reader: \(afterTheReaders)")
    }

    /// The store failure `body` throws, `nil` when it returns.
    private static func failure(_ body: () async throws -> Void) async -> StoreFailure? {
        do {
            try await body()
            return nil
        } catch {
            return error as? StoreFailure
        }
    }

    /// The store failure the open in `body` throws, `nil` when it returns.
    private static func openFailure(_ body: () throws(StoreFailure) -> Void) -> StoreFailure? {
        do {
            try body()
            return nil
        } catch {
            return error
        }
    }
}

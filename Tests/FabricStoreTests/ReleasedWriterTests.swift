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

    /// The generation is raised and then the writer cannot be built from the lease (here: the lease names another store,
    /// the writer's first check), with a reader of the process open on the store. The lease is consumed by the failed
    /// build and its lock released with it, no writer connection is left, nothing more is written than the acquisition's
    /// bump (generation N + 1, under which no commit exists), and the next owner acquires at once, owns at N + 2 and
    /// writes, which the open reader reads. The coordinator above reports the start failure and waits for a change or a
    /// backoff (`AccountRuntime.start`, `OwnershipCoordinator`), so the account is left owned by nobody until then.
    @Test func writerThatCannotBeBuiltAfterTheBumpLeavesTheLockFreeAndTheNextOwnerWrites() async throws {
        // Arrange
        let world = try StoreFixture.fresh()
        let elsewhere = try StoreFixture.fresh()
        let first = try await world.writer(checkpoints: .manual)
        try await first.insertProbe(label: "first owner")
        await first.release()
        let readers = try world.readers()
        _ = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }
        let file = world.store.paths.store
        let lease = try await world.acquirer().acquire(world.store, as: .app, wait: .immediate)
        let bumped = lease.generation
        let bytesAfterTheBump = try FileBytes.databaseDigests(file)

        // Act
        let failure: StoreFailure?
        do {
            _ = try FencedWriter(store: elsewhere.store, lease: lease, registry: .empty, sealing: world.keys, feed: ChangeFeed(), checkpoints: .manual)
            failure = nil
        } catch {
            failure = error
        }
        let logAfterTheFailure = try HeldDescriptors.held(onLogOf: file)
        let bytesAfterTheFailure = try FileBytes.databaseDigests(file)
        let next = try await world.writer(checkpoints: .manual)
        try await next.insertProbe(label: "next owner")
        let read = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }.value
        await next.release()

        // Assert
        #expect(failure == .constraint(ConstraintName(kind: .storeInvariant, detail: "the lease covers another store")))
        #expect(bumped.value == first.generation.value + 1)
        #expect(logAfterTheFailure.writable == 0, "no writer connection after the failed build: \(logAfterTheFailure)")
        #expect(bytesAfterTheFailure == bytesAfterTheBump)
        #expect(next.generation.value == bumped.value + 1)
        #expect(read == ["first owner", "next owner"])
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

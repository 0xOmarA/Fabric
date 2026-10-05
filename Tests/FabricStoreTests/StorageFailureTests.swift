import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A10, storage part (the full system run is W13.1's): storage failures never delete data (C15, C26, C79).
/// The `corrupt` part is `CorruptionTests`, the `schemaTooNew` part `SchemaEvolutionTests`.
@Suite(.serialized, .scratchDirectory)
struct StorageFailureTests {
    /// A 64 MB disk image filled during writes: the write fails with `diskFull`, every committed row and the
    /// database file's bytes are unchanged, and after space is freed the same write commits once.
    @Test func storageFailuresNeverDeleteData() async throws {
        // Arrange
        let image = try DiskImage.mount(megabytes: 64)
        defer { image.detach() }
        let fixture = try StoreFixture(rootURL: image.mountPoint.appending(path: "Fabric"))
        let writer = try await fixture.writer()
        for index in 0..<10 {
            try await writer.insertProbe(label: "committed \(index)")
        }
        let filler = try image.fill()
        let committedBefore = try await fixture.labels()
        let fileBefore = try FileBytes.digest(fixture.store.paths.store)
        let bulk = (0..<400).map { "bulk \($0) " + String(repeating: "x", count: 4000) }

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            try await Self.insertAll(bulk, writer: writer)
        }
        let committedAfterFailure = try await fixture.labels()
        let fileAfterFailure = try FileBytes.digest(fixture.store.paths.store)
        try FileManager.default.removeItem(at: filler)
        try await Self.insertAll(bulk, writer: writer)
        let committedAfterResume = try await fixture.labels()

        // Assert
        #expect(failure == .diskFull)
        #expect(committedAfterFailure == committedBefore)
        #expect(fileAfterFailure == fileBefore)
        #expect(committedAfterResume == committedBefore + bulk)
    }

    /// BB-A10 storage part, key unavailable: a write that needs the sealing key fails with the typed wait
    /// and leaves the store's rows and file bytes unchanged.
    @Test func unavailableSealingKeyWritesNothing() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        try await writer.insertProbe(label: "kept")
        let fileBefore = try FileBytes.digest(fixture.store.paths.store)
        fixture.keys.makeUnavailable(.interactionRequired)

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
                try txn.execute(ProbeInsert.item, Parameters("!r:example.org", "unsealed part", Int64(1)), effect: .bookkeeping)
                let blob = try txn.seal([1, 2, 3], column: ProbeModule.secretColumn, rowKey: [1])
                try txn.execute(ProbeSecretWrite.put, Parameters([UInt8]([1]), blob), effect: .bookkeeping)
            }
        }

        // Assert
        #expect(failure == .sealingKeyUnavailable(.interactionRequired))
        #expect(try await fixture.labels() == ["kept"])
        #expect(try FileBytes.digest(fixture.store.paths.store) == fileBefore)
    }

    /// Inserts every label in one transaction.
    private static func insertAll(_ labels: [String], writer: FencedWriter) async throws {
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            for label in labels {
                try txn.execute(ProbeInsert.item, Parameters("!bulk:example.org", label, Int64(1)), effect: .bookkeeping)
            }
        }
    }
}

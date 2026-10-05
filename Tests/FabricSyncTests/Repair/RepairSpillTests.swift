import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The spill file under damage (DC 6.9, R3-INTEGRITY-06): `applyState` reads it one batch at a time, so damage
/// part-way through a chunk is found only when a batch reaches it. The scripted `/state` is a weaker oracle for
/// the server; the reading rules are Fabric's.
@Suite(.serialized, .scratchDirectory)
struct RepairSpillTests {
    /// A spill file cut part-way through its records: the first `applyState` applies the whole records before the
    /// cut and continues, the next one finds the cut at its first batch, writes nothing and asks for the snapshot
    /// again, and the repair then succeeds with every key of the snapshot and no spill file left.
    @Test func truncatedSpillFileAppliesWholeRecordsThenRefetchesSnapshot() async throws {
        // Arrange
        let room = try ServerRoom(tag: "cut", head: 11)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 60, name: "Cut"))
        var driver = RepairDriver(fixture)
        try await driver.advance()
        try await driver.advance()
        let handle = try FileHandle(forUpdating: driver.spillFile)
        let size = try handle.seekToEnd()
        try handle.truncate(atOffset: size * 3 / 5)
        try handle.close()

        // Act
        try await driver.finish()
        let keys = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateKeyCount.of, NoBindings()).first ?? 0 }
        let spillLeft = FileManager.default.fileExists(atPath: driver.spillFile.path(percentEncoded: false))

        // Assert
        #expect(Array(driver.transactions.map(\.step).prefix(5)) == [.capture, .fetchState, .applyState, .applyState, .fetchState])
        #expect(driver.state == .succeeded)
        #expect(await fixture.server.requests(.state).count == 2)
        #expect(keys == 62)
        #expect(!spillLeft)
    }
}

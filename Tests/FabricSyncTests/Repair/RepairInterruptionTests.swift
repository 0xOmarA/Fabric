import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A `sync.repairRoom` cut between its `applyState` chunks (DC 6.9 `snapshotMissing`, backbone 2.1; attacks
/// R3-INTEGRITY-06, R3-PERFORMANCE-03), by in-process fault injection instead of a killed process: the crash point
/// `repair.afterStateChunk` fails chunk `k`'s transaction, so the store holds exactly chunks `0..<k`, as a kill before
/// that commit leaves it. The new owner's acquisition empties `staging/spill/`, so it finds the snapshot gone, fetches
/// `/state` again (the server's state has changed meanwhile) and completes from that fresh snapshot.
///
/// Snapshot chunking is count-based, so a 500-member room in chunks of 50 keys is the production shape of a 20,000-member
/// room in chunks of 2,000 (ten full chunks and a short last one) at a fortieth of the cost. The scripted `/state` is a weaker oracle for the
/// server; the chunking, the refetch and the deletions are Fabric's.
@Suite(.scratchDirectory)
struct RepairInterruptionTests {
    /// The keys of one `applyState` chunk.
    static let chunkKeys = 50

    /// Interrupted after chunk `k` (0, 1, 4 and 9 of the first snapshot's 11), the store holds exactly the snapshot's
    /// first `50 × k` records; the resumed repair finds its spill file gone, refetches, and applies the second snapshot
    /// (475 members) in exactly 10 chunks after the one that found the file missing. The room then holds exactly that
    /// snapshot's 477 keys (the 25 members absent from it are deleted), it is healthy, two `/state` requests were made,
    /// and no spill file is left.
    @Test(arguments: [0, 1, 4, 9])
    func repairInterruptedAfterAnyStateChunkResumesFromAFreshSnapshot(chunk: Int) async throws {
        // Arrange
        let room = try ServerRoom(tag: "ri", head: 11)
        let limits = try SnapshotChunkLimits(events: Self.chunkKeys, bytes: 2 * 1_024 * 1_024, batch: 25)
        let fixture = try await PaginationFixture.make(room, snapshotLimits: limits)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 500, name: "Large"))
        var driver = RepairDriver(fixture)
        let rule = CrashScopeRule(name: "repair.afterStateChunk", match: .occurrence(chunk + 1), action: .fail)
        let interruption = await CrashPoints.withRules([rule], world: fixture.schema.rootURL) { _ async -> RepairInterruption in
            do {
                try await driver.finish()
                return .notInterrupted(driver.state)
            } catch {
                return .interrupted(at: driver.step)
            }
        }
        let membersAtInterruption = try await Self.snapshotMembers(fixture)
        for file in try FileManager.default.contentsOfDirectory(at: fixture.schema.store.paths.spill, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: file)
        }
        await fixture.server.setState(ScriptedState.room(room, members: 475, name: "Large"))
        var resumed = RepairDriver(resuming: driver)

        // Act
        try await resumed.finish()
        let members = try await Self.snapshotMembers(fixture)
        let keys = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateKeyCount.of, NoBindings()).first ?? 0 }
        let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: room.room, in: snapshot) }
        let stateRequests = await fixture.server.requests(.state).count
        let spillLeft = FileManager.default.fileExists(atPath: resumed.spillFile.path(percentEncoded: false))

        // Assert
        #expect(interruption == .interrupted(at: .applyState))
        #expect(membersAtInterruption == Array(0..<max(0, Self.chunkKeys * chunk - 1)))
        #expect(resumed.transactions.map(\.step).prefix(1) == [.applyState])
        #expect(resumed.transactions.filter { $0.step == .applyState }.count == 11)
        #expect(resumed.state == .succeeded)
        #expect(members == Array(0..<475))
        #expect(keys == 477)
        guard case .healthy = health else {
            Issue.record("the repaired room is not healthy: \(health)")
            return
        }
        #expect(stateRequests == 2)
        #expect(!spillLeft)
    }

    /// The indexes `i` of the scripted snapshot's members `@u<i>:server.example` the room's state holds, ascending.
    static func snapshotMembers(_ fixture: PaginationFixture) async throws -> [Int] {
        try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(SnapshotMemberKeys.all, NoBindings()) }
            .compactMap { key in Int(key.dropFirst(2).prefix { $0 != ":" }) }
            .sorted()
    }
}

/// How the armed first pass of a repair ended.
enum RepairInterruption: Sendable, Equatable {
    /// The crash point failed the step that was to run next.
    case interrupted(at: RepairStep)
    /// The repair ended without reaching the armed chunk.
    case notInterrupted(RepairDriverState)
}

/// The state keys of the scripted snapshot's members.
enum SnapshotMemberKeys: StoreQuery {
    /// Every `m.room.member` key of a `@u<i>:server.example` user.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The state key.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT state_key FROM room_state WHERE type = 'm.room.member' AND state_key LIKE '@u%:server.example'"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

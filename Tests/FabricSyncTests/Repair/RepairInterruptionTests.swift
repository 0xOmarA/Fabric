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
/// Snapshot chunking is count-based, so a 100-member room in chunks of 10 keys read 5 at a time is the production shape
/// of a 20,000-member room in chunks of 2,000 (ten full chunks and a short last one, two or more read batches per chunk)
/// at a two-hundredth of the cost. The scripted
/// `/state` is a weaker oracle for the server; the chunking, the refetch and the deletions are Fabric's.
@Suite(.scratchDirectory)
struct RepairInterruptionTests {
    /// The keys of one `applyState` chunk.
    static let chunkKeys = 10

    /// Interrupted after chunk `k` (0, 1, 4 and 9 of the first snapshot's 11), the store holds exactly the snapshot's
    /// first `10 × k` records; the resumed repair finds its spill file gone, refetches, and applies the second snapshot
    /// in exactly 11 chunks after the one that found the file missing. That snapshot is the room after a mass departure
    /// and a removed name: 18 of the 100 members still joined, the other 82 listed as left (a server's state keeps
    /// every member's event), no `m.room.name`. The room then holds exactly its 101 keys: every member key, exactly
    /// the 18 joined, and the name the first snapshot wrote deleted as a key the complete snapshot no longer has
    /// (members are never deleted, DC 6.4), whichever chunk the interruption cut; it is healthy, two `/state`
    /// requests were made, and no spill file is left.
    @Test(arguments: [0, 1, 4, 9])
    func repairInterruptedAfterAnyStateChunkResumesFromAFreshSnapshot(chunk: Int) async throws {
        // Arrange
        let room = try ServerRoom(tag: "ri", head: 11)
        let limits = try SnapshotChunkLimits(events: Self.chunkKeys, bytes: 2 * 1_024 * 1_024, batch: 5)
        let fixture = try await PaginationFixture.make(room, snapshotLimits: limits)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 100, name: "Large"))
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
        await fixture.server.setState(ScriptedState.room(room, members: 100, joined: 18))
        var resumed = RepairDriver(resuming: driver)

        // Act
        try await resumed.finish()
        let members = try await Self.snapshotMembers(fixture)
        let joined = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(JoinedSnapshotMembers.all, NoBindings()) }
            .compactMap(Self.memberIndex).sorted()
        let names = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(RoomNameKeys.all, NoBindings()).first ?? 0 }
        let keys = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateKeyCount.of, NoBindings()).first ?? 0 }
        let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: room.room, in: snapshot) }
        let stateRequests = await fixture.server.requests(.state).count
        let spillLeft = FileManager.default.fileExists(atPath: resumed.spillFile.path(percentEncoded: false))

        // Assert
        #expect(interruption == .interrupted(at: .applyState))
        #expect(membersAtInterruption == Array(0..<max(0, Self.chunkKeys * chunk - 1)))
        #expect(resumed.transactions.map(\.step).prefix(1) == [.applyState])
        #expect(resumed.transactions.filter { $0.step == .applyState }.count == 12)
        #expect(resumed.state == .succeeded)
        #expect(members == Array(0..<100))
        #expect(joined == Array(0..<18))
        #expect(names == 0)
        #expect(keys == 101)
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
            .compactMap(memberIndex).sorted()
    }

    /// The index `i` of the scripted member `@u<i>:server.example`.
    static func memberIndex(_ user: String) -> Int? {
        Int(user.dropFirst(2).prefix { $0 != ":" })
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

/// The scripted snapshot's members the room's member index holds as joined.
enum JoinedSnapshotMembers: StoreQuery {
    /// Every joined `@u<i>:server.example` member.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The user ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT user_id FROM room_member WHERE membership = 1 AND user_id LIKE '@u%:server.example'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts the stored `m.room.name` keys.
enum RoomNameKeys: StoreQuery {
    /// Every room's.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM room_state WHERE type = 'm.room.name'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

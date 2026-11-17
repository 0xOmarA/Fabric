import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricWork
import Foundation
import Testing

/// What build 6 left queued, read by this build (U-A-1): the inbox build 6's own code wrote (`Build6Root`, commit
/// `795dd0509`) is migrated to inbox version 2 with its row kept, unstamped, and the program's `join_conversation` it
/// holds, once the program's step is allowed, is imported held as written in an older version of Fabric, never run by
/// itself.
@Suite(.serialized, .scratchDirectory)
struct OlderBuildQueueTests {
    /// Build 6's queued join: imported, parked for the person, its mark saying an older version wrote it.
    @Test func aJoinBuildSixQueuedIsHeldAsWrittenInAnOlderVersion() async throws {
        // Arrange
        let root = try Build6Root.copy("older-queue")
        _ = try await root.world()
        let store = try await AgentStatusStore.open(root.paths, profile: .app)
        _ = try await store.insertAccessStep(root.allowedStep(for: root.queued))
        let owner = try await root.owner()
        let entries = try await owner.inbox.entries(limit: 10)
        let importer = CommandImporter(
            inbox: owner.inbox, writer: owner.writer, handlers: owner.handlers, time: ManualTimeSource().timeSource, agentGate: root.gate(),
            account: GrantWorld.alice, build: [7, 7, 7])

        // Act
        _ = try await importer.importPending()
        let held = try await owner.readers.read { snapshot throws(StoreFailure) -> (IntentState?, ParkReason?, Bool) in
            guard case .found(let header) = try IntentRecords.header(of: IntentID(root.queued), in: snapshot) else {
                return (nil, nil, false)
            }
            let reason: ParkReason? = if case .known(let reason) = header.parkReason { reason } else { nil }
            return (header.state, reason, try IntentRecords.writtenInOlderVersion(IntentID(root.queued), in: snapshot))
        }.value

        // Assert
        #expect(entries.count == 1)
        #expect(entries.allSatisfy { if case .readable(let row) = $0 { row.stamp == nil } else { false } })
        #expect(held.0 == .parked)
        #expect(held.1 == .noConnection)
        #expect(held.2)
    }
}

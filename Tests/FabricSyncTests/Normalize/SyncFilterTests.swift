import CryptoKit
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import Foundation
import Testing

/// The inline filters of DC 6.2 and the position digest of backbone 2.3. The oracle is the filter JSON of DC 6.2's
/// table and CryptoKit's SHA-256, which Fabric's digest code does not use.
struct SyncFilterTests {
    /// The live filters never lazy-load members and restrict no timeline or state type; the agent's excludes presence
    /// and typing; both share one digest, so a handover between roles never resets continuity, while a filter that
    /// restricts state types (the skeleton's) has another.
    @Test func liveFiltersNeverLazyLoadAndShareOneDigestAcrossRoles() throws {
        // Arrange
        let app = SyncFilter.live(.app)
        let agent = SyncFilter.live(.agent)

        // Act
        let appRoot = try JSONDocument.parse(Array(app.text.utf8)).root
        let agentRoot = try JSONDocument.parse(Array(agent.text.utf8)).root

        // Assert
        #expect(try appRoot.member("room").member("state").decode(Bool.self, at: "lazy_load_members") == false)
        #expect(appRoot["room"]?["timeline"]?["types"] == nil)
        #expect(try appRoot.member("room").member("timeline").decode(Int64.self, at: "limit") == 20)
        #expect(try agentRoot.member("presence").member("types").elements().isEmpty)
        #expect(try agentRoot.member("room").member("ephemeral").decode([String].self, at: "not_types") == ["m.typing"])
        #expect(app.digest == agent.digest)
        #expect(app.digest != SyncFilter.skeleton(.initialLogin).digest)
    }

    /// The skeleton after a continuity loss asks for receipts, the first skeleton does not; both lazy-load the summary
    /// state types with one timeline event.
    @Test func skeletonAfterContinuityLossAsksForReceipts() throws {
        // Arrange
        let first = try JSONDocument.parse(Array(SyncFilter.skeleton(.initialLogin).text.utf8)).root
        let again = try JSONDocument.parse(Array(SyncFilter.skeleton(.afterContinuityLoss).text.utf8)).root

        // Act
        let firstTypes = try first.member("room").member("ephemeral").decode([String].self, at: "types")
        let againTypes = try again.member("room").member("ephemeral").decode([String].self, at: "types")

        // Assert
        #expect(firstTypes.isEmpty)
        #expect(againTypes == ["m.receipt"])
        #expect(try again.member("room").member("state").decode(Bool.self, at: "lazy_load_members"))
        #expect(try again.member("room").member("state").decode([String].self, at: "types") == SummaryStateTypes.types)
        #expect(try again.member("room").member("timeline").decode(Int64.self, at: "limit") == 1)
    }

    /// Both skeletons include left rooms (`room.include_leave`, DC 6.5), so a new store learns the rooms the list
    /// holds after a removal or a ban; the live filters do not, since an incremental response carries every leave of
    /// its window.
    @Test func skeletonsIncludeLeftRoomsAndTheLiveFiltersDoNot() throws {
        // Arrange
        let filters: [SyncFilter] = [.skeleton(.initialLogin), .skeleton(.afterContinuityLoss), .live(.app), .live(.agent)]

        // Act
        let flags = try filters.map { filter in
            try JSONDocument.parse(Array(filter.text.utf8)).root.member("room").decodeIfPresent(Bool.self, at: "include_leave")
        }

        // Assert
        #expect(flags == [true, true, nil, nil])
    }

    /// The digest of an incremental request is SHA-256 of its `since`; a skeleton's is SHA-256 of "skeleton" and the
    /// big-endian epoch it starts, so two continuity losses never share an episode.
    @Test func positionDigestsFollowBackboneTwoThree() throws {
        // Arrange
        let token = try SyncToken("s72_19_4")
        let epochTwo = PlannedPosition.skeleton(epoch: ContinuityEpoch(value: 2))
        let epochThree = PlannedPosition.skeleton(epoch: ContinuityEpoch(value: 3))

        // Act
        let incremental = try PlannedPosition.incremental(token, epoch: ContinuityEpoch(value: 2)).digest()
        let two = try epochTwo.digest()
        let three = try epochThree.digest()

        // Assert
        #expect(incremental.bytes == Array(SHA256.hash(data: Data("s72_19_4".utf8))))
        #expect(two.bytes == Array(SHA256.hash(data: Data("skeleton".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 2]))))
        #expect(two != three)
    }
}

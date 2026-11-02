import FabricCore
import FabricE2EE
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Agent access's read seam (agent access 6.0, 4.10; CR-W12-53 (6)): every room-scoped read repository of FabricSync
/// and FabricE2EE is `AgentRoomReadable`, built for one room the grant's resolver returned, and reads that room only.
@Suite(.scratchDirectory)
struct AgentReadModelTests {
    /// The room-scoped read repositories of FabricSync, kept beside `Sources/FabricSync/Repositories/Room/`.
    static let syncRoomRepositories: [any AgentRoomReadable.Type] = [
        RoomTimelineRepository.self, RoomFactsRepository.self, RoomSummaryRepository.self, RoomRelationsRepository.self,
    ]
    /// The room-scoped read repositories of FabricE2EE, kept beside `Sources/FabricE2EE/Repositories/Room/`.
    static let e2eeRoomRepositories: [any AgentRoomReadable.Type] = [RoomSharingRepository.self]

    /// Each target's room repositories folder declares exactly the types its list names, and the list's element type
    /// makes each of them `AgentRoomReadable`: a new room-scoped repository without the conformance, or one the list
    /// does not name, fails here.
    @Test func everyRoomScopedReadRepositoryIsAgentRoomReadable() throws {
        // Arrange
        let folders = [
            ("Sources/FabricSync/Repositories/Room", Self.syncRoomRepositories),
            ("Sources/FabricE2EE/Repositories/Room", Self.e2eeRoomRepositories),
        ]

        // Act
        let found = try folders.map { folder, _ in try Self.declaredTypes(in: Repository.root.appending(path: folder, directoryHint: .isDirectory)) }

        // Assert
        for ((folder, listed), declared) in zip(folders, found) {
            #expect(declared == Set(listed.map { String(describing: $0) }), "\(folder)")
        }
    }

    /// Two joined rooms, each with its own message and reaction and the second with a sharing override: each
    /// repository built for the first room reads the first room's timeline, membership, summary, relations and
    /// sharing settings, and an event of the second room reads as not in the room.
    @Test func roomRepositoriesReadOnlyTheirOwnRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let first = SendHarness.room
        let second = try RoomId("!other:example.org")
        try await harness.join(second)
        try await Self.place(first, [UnreadEvent.message("$first"), UnreadEvent.reaction("$first-like", to: try EventId("$first"))], in: harness)
        try await Self.place(second, [UnreadEvent.message("$second"), UnreadEvent.reaction("$second-like", to: try EventId("$second"))], in: harness)
        try await harness.write { txn throws(StoreFailure) in try SharingPolicyStore.setOverride(.verifiedUsersOnly, room: second, in: &txn) }
        let scope = AccountReadScope(readers: harness.readers, migrations: .empty, rooms: .everyRoom)
        let visible = VisibleRoom(resolvedByGrant: first)
        let unjoined = VisibleRoom(resolvedByGrant: try RoomId("!never:example.org"))

        // Act
        let window = try await RoomTimelineRepository(scope: scope, room: visible).window(.latest(try WindowRows(20))).value
        let membership = try await RoomFactsRepository(scope: scope, room: visible).ownMembership()
        let elsewhere = try await RoomFactsRepository(scope: scope, room: unjoined).ownMembership()
        let summary = try await RoomSummaryRepository(scope: scope, room: visible).summary()
        let summaries = try await harness.read { snapshot throws(StoreFailure) in
            [try RoomSummaryRead.summary(of: first, in: snapshot), try RoomSummaryRead.summary(of: second, in: snapshot)]
        }
        let relations = RoomRelationsRepository(scope: scope, room: visible)
        let own = try await relations.reactions(on: try EventId("$first"))
        let other = try await relations.reactions(on: try EventId("$second"))
        let sharing = try await RoomSharingRepository(scope: scope, room: visible).settings()

        // Assert
        guard case .window(let rows) = window else {
            Issue.record("the first room's timeline had no window")
            return
        }
        let events = rows.items.compactMap { row -> EventId? in
            guard case .event(let event) = row.id else { return nil }
            return event
        }
        #expect(events.contains(try EventId("$first")))
        #expect(!events.contains(try EventId("$second")))
        #expect(membership == .known(.joined))
        #expect(elsewhere != .known(.joined))
        #expect(summary == summaries[0])
        #expect(summary != summaries[1])
        guard case .inRoom(let groups) = own else {
            Issue.record("the first room's message read as not in the room")
            return
        }
        #expect(groups.map(\.key) == ["+1"])
        #expect(other == .notInRoom)
        #expect(sharing.room == .inheritsAccount)
    }

    /// Merges `events` at `room`'s live end as one sync batch.
    static func place(_ room: RoomId, _ events: [UnreadEvent], in harness: SendHarness) async throws {
        let edges = try UnreadEdges.first()
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
            }
        }
    }

    /// The names of the top-level types the Swift files of `folder` declare.
    static func declaredTypes(in folder: URL) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        let declaration = /^(?:package |internal |private |fileprivate )?(?:final )?(?:struct|enum|class|actor|protocol) ([A-Za-z0-9_]+)/.anchorsMatchLineEndings()
        var names: Set<String> = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: declaration) {
                names.insert(String(match.output.1))
            }
        }
        return names
    }
}

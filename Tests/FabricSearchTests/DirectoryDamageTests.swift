import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// FTS5 damage in the room and people directories degrades room and people search and nothing else (DC failure
/// table, 14.6, 14.8): the writes that carry membership, room state and summaries still commit, the damage
/// requests the directory rebuild alone, and the rebuild recomputes every row from room state while the message
/// index stays as it was.
@Suite(.serialized, .scratchDirectory)
struct DirectoryDamageTests {
    /// The room every test uses.
    static let team = TestIDs.room("team")
    /// A member stored before the damage.
    static let dave = TestIDs.user("@dave:fabric.test")
    /// A member who joins after the damage.
    static let erin = TestIDs.user("@erin:fabric.test")

    /// A membership change stored after a flipped structure byte in any directory table commits, requests only
    /// the directory rebuild, and after the drain the room is found by name and by the new member, both members
    /// are found as people, and the message index holds the same rows.
    @Test(arguments: FullTextTable.directories)
    func membershipChangeAfterFlippedDirectoryByteCommitsAndRebuildsDirectoriesOnly(table: FullTextTable) async throws {
        // Arrange
        let damaged = try await Self.damagedStore(table)
        let search = DirectorySearch(readers: damaged.readers)

        // Act
        try await damaged.setRoom(
            Self.team, own: .joined, members: [TestMember(user: Self.erin, membership: "join", displayName: "Erin Quill")])
        let requested = try await damaged.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }
        let rows = try await IndexRows.read(damaged, room: Self.team)
        let report = try await damaged.drain()
        let byName = try await search.rooms(matching: UserText("planning"), limit: 10)
        let byNewMember = try await search.rooms(matching: UserText("quill"), limit: 10)
        let newPerson = try await search.people(matching: UserText("quill"), limit: 10)
        let oldPerson = try await search.people(matching: UserText("orsted"), limit: 10)
        let messages = try await damaged.searchAll("agenda")
        let after = try await IndexRows.read(damaged, room: Self.team)

        // Assert
        #expect(requested == [.directories])
        #expect(rows.documents == 3)
        #expect(rows.pending.isEmpty)
        #expect(report.filter { $0 == SearchVerificationJob.name }.count == 1)
        #expect(byName == [Self.team])
        #expect(byNewMember == [Self.team])
        #expect(newPerson.map(\.user) == [Self.erin])
        #expect(oldPerson.map(\.user) == [Self.dave])
        #expect(messages.count == 3)
        #expect(after == rows)
        await damaged.close()
    }

    /// People marks left for the `searchIndex` job when `people_tri` is damaged: the job's failing mark requests
    /// the directory rebuild rather than a message-index rebuild, the job yields to it, one rebuild runs, and the
    /// drain ends with the joined room's members found and the message index unchanged.
    @Test func peopleMarksAfterFlippedPeopleByteRebuildDirectoriesOnceAndDrain() async throws {
        // Arrange
        let damaged = try await Self.damagedStore(.peopleTrigram) { store in
            try await store.setRoom(
                TestIDs.room("second"), own: .joined,
                members: [
                    TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice"),
                    TestMember(user: TestIDs.user("@frank:fabric.test"), membership: "join", displayName: "Frank Nadir"),
                ])
        }
        let before = try await IndexRows.read(damaged, room: Self.team)
        let search = DirectorySearch(readers: damaged.readers)

        // Act
        let report = try await damaged.drain(passLimit: 20)
        let frank = try await search.people(matching: UserText("nadir"), limit: 10)
        let dave = try await search.people(matching: UserText("orsted"), limit: 10)
        let after = try await IndexRows.read(damaged, room: Self.team)

        // Assert
        #expect(report.filter { $0 == SearchVerificationJob.name }.count == 1)
        #expect(frank.map(\.user) == [TestIDs.user("@frank:fabric.test")])
        #expect(dave.map(\.user) == [Self.dave])
        #expect(after == before)
        #expect(after.documents == 3)
        await damaged.close()
    }

    /// A store whose `team` room is joined, named "Quarterly Planning", holds Alice and Dave and three indexed
    /// messages, with every job drained; then `prepare` runs, the store is closed, `table`'s structure record is
    /// flipped, and the store is opened again.
    static func damagedStore(
        _ table: FullTextTable, prepare: (SearchStore) async throws -> Void = { _ in }
    ) async throws -> SearchStore {
        let store = try await SearchStore.make(named: "directory-damage")
        try await store.setRoom(
            team, own: .joined, name: "Quarterly Planning",
            members: [
                TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice"),
                TestMember(user: dave, membership: "join", displayName: "Dave Örsted"),
            ])
        try await store.store(
            (0..<3).map { TestEvent.text("agenda\($0)", "agenda item \($0)", at: Int64(1_000_000 + $0 * 1_000)) }, in: team)
        _ = try await store.drain()
        try await prepare(store)
        let root = store.root
        await store.close()
        try await StoreSurgery.flipStructureByte(root: root, of: table)
        return try await SearchStore.open(root: root)
    }
}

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
    /// the directory rebuild, and after the drain the room is found by name (and not by the new member: a named room
    /// is offered by its own name only, DC 14.6), both members are found as people, and the message index holds the
    /// same rows.
    @Test(arguments: FullTextTable.directories)
    func membershipChangeAfterFlippedDirectoryByteCommitsAndRebuildsDirectoriesOnly(table: FullTextTable) async throws {
        // Arrange
        let damaged = try await Self.damagedStore(table)
        let search = DirectorySearch(readers: damaged.readers, damage: RecordingDamage())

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
        #expect(byNewMember.isEmpty)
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
        let search = DirectorySearch(readers: damaged.readers, damage: RecordingDamage())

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

    /// A damaged first leaf in any directory table, which no write reads: a membership change still commits and
    /// requests nothing, the first room or people query that reads the leaf fails, its report requests the
    /// directory rebuild alone (people search reporting through `DirectorySearch`), and after the drain the same
    /// query finds the room or the person again (DC 14.8).
    @Test(arguments: FullTextTable.directories)
    func leafDamageOnlyQueriesSeeIsReportedAndRebuilt(table: FullTextTable) async throws {
        // Arrange
        let damaged = try await Self.damagedStore(table, block: .firstLeaf)
        let sink = RequestingDamage(store: damaged)
        let search = DirectorySearch(readers: damaged.readers, damage: sink)

        // Act
        try await damaged.setRoom(
            Self.team, own: .joined, members: [TestMember(user: Self.erin, membership: "join", displayName: "Erin Quill")])
        let afterWrite = try await damaged.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }
        let broken = await Self.probe(table, in: search)
        let afterQuery = try await damaged.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }
        let report = try await damaged.drain()
        let repaired = await Self.probe(table, in: search)

        // Assert
        #expect(afterWrite.isEmpty)
        #expect(broken == .damaged)
        #expect(sink.targets == [.directories])
        #expect(afterQuery == [.directories])
        #expect(report.filter { $0 == SearchVerificationJob.name }.count == 1)
        #expect(repaired == Self.expected(table))
        await damaged.close()
    }

    /// A store whose `team` room is joined, named "Quarterly Planning 企画会議", holds Alice and Dave ("Dave Örsted
    /// 戴夫斯") and three indexed
    /// messages, with every job drained; then `prepare` runs, the store is closed, `table`'s `block` is damaged,
    /// and the store is opened again.
    static func damagedStore(
        _ table: FullTextTable, block: DataBlock = .structure, prepare: (SearchStore) async throws -> Void = { _ in }
    ) async throws -> SearchStore {
        let store = try await SearchStore.make(named: "directory-damage")
        try await store.setRoom(
            team, own: .joined, name: "Quarterly Planning 企画会議",
            members: [
                TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice"),
                TestMember(user: dave, membership: "join", displayName: "Dave Örsted 戴夫斯"),
            ])
        try await store.store(
            (0..<3).map { TestEvent.text("agenda\($0)", "agenda item \($0)", at: Int64(1_000_000 + $0 * 1_000)) }, in: team)
        _ = try await store.drain()
        try await prepare(store)
        let root = store.root
        await store.close()
        switch block {
        case .structure: try await StoreSurgery.flipStructureByte(root: root, of: table)
        case .firstLeaf: try await StoreSurgery.corruptFirstLeafHeader(root: root, of: table)
        }
        return try await SearchStore.open(root: root)
    }

    /// Runs the query that reads `table`: rooms by "企画会議" (trigram: every term three or more characters of a
    /// script without spaces, DC 14.6) or "qu" (word), people by "戴夫斯" (trigram) or "da" (word) through
    /// `PeopleSearch` with an empty server directory.
    static func probe(_ table: FullTextTable, in search: DirectorySearch) async -> DirectoryProbe {
        let people = PeopleSearch(directory: search, server: FakePeopleServer(directory: []))
        do throws(StoreFailure) {
            switch table {
            case .roomTrigram: return .found(try await search.rooms(matching: UserText("企画会議"), limit: 10).map(\.rawValue))
            case .roomWord: return .found(try await search.rooms(matching: UserText("qu"), limit: 10).map(\.rawValue))
            case .peopleTrigram: return .found(try await people.people(matching: UserText("戴夫斯")).people.map(\.user.rawValue))
            case .peopleWord: return .found(try await people.people(matching: UserText("da")).people.map(\.user.rawValue))
            case .messages: return .found([])
            }
        } catch .corruptProjection(SearchIndex.name) {
            return .damaged
        } catch {
            return .failed("\(error)")
        }
    }

    /// What `probe` finds in an intact store: the room for the room tables, Dave for the people tables.
    static func expected(_ table: FullTextTable) -> DirectoryProbe {
        switch table {
        case .roomTrigram, .roomWord: .found([team.rawValue])
        case .peopleTrigram, .peopleWord: .found([dave.rawValue])
        case .messages: .found([])
        }
    }
}

/// What a directory query of a test returned.
enum DirectoryProbe: Equatable {
    /// These IDs, in result order.
    case found([String])
    /// FTS5 damage (`corruptProjection` naming the search projection).
    case damaged
    /// Another failure, described.
    case failed(String)
}

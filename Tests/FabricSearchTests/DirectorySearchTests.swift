import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// Room and people search over the local directories (DC 14.6, SEARCH-06).
@Suite(.serialized, .scratchDirectory)
struct DirectorySearchTests {
    /// The switcher finds rooms offline by name with a diacritic-free query, by a three-letter substring of the
    /// topic, and an unnamed DM by its member's display name; a left room disappears from the directory.
    @Test func offlineSwitcherFindsObscureRoomAndUnnamedDmMember() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let carol = TestIDs.user("@carol:fabric.test")
        let named = TestIDs.room("named")
        let dm = TestIDs.room("dm")
        let left = TestIDs.room("left")
        try await store.setRoom(named, own: .joined, name: "Société Générale", topic: "quarterly obscurities")
        try await store.setRoom(
            dm, own: .joined,
            members: [
                TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice"),
                TestMember(user: carol, membership: "join", displayName: "Carol Zyx"),
            ])
        try await store.setRoom(left, own: .joined, name: "Société Ancienne")
        try await store.setRoom(left, own: .left)
        let search = DirectorySearch(readers: store.readers, damage: RecordingDamage())

        // Act
        let byName = try await search.rooms(matching: UserText("societe"), limit: 10)
        let byTopic = try await search.rooms(matching: UserText("scur"), limit: 10)
        let byMember = try await search.rooms(matching: UserText("zyx"), limit: 10)
        let byPrefix = try await search.rooms(matching: UserText("so"), limit: 10)

        // Assert
        #expect(byName == [named])
        #expect(byTopic == [named])
        #expect(byMember == [dm])
        #expect(byPrefix == [named])
        await store.close()
    }

    /// People search finds members of joined rooms by display name and user ID; a member who left every shared
    /// room is dropped. The account's own join changes every member's shared rooms, so those rows come from the
    /// `searchIndex` job, which the test drains.
    @Test func peopleSearchFindsJoinedMembersByNameAndUserId() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("team")
        let dave = TestIDs.user("@dave:fabric.test")
        let erin = TestIDs.user("@erin:fabric.test")
        try await store.setRoom(
            room, own: .joined,
            members: [
                TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice"),
                TestMember(user: dave, membership: "join", displayName: "Dave Örsted"),
                TestMember(user: erin, membership: "join", displayName: "Erin"),
            ])
        try await store.setRoom(room, own: .joined, members: [TestMember(user: erin, membership: "leave", displayName: "Erin")])
        _ = try await store.drain()
        let search = DirectorySearch(readers: store.readers, damage: RecordingDamage())

        // Act
        let byName = try await search.people(matching: UserText("orsted"), limit: 10)
        let byId = try await search.people(matching: UserText("dave:fabric"), limit: 10)
        let leftMember = try await search.people(matching: UserText("erin"), limit: 10)

        // Assert
        #expect(byName.map(\.user) == [dave])
        #expect(byName.first?.displayNames == [UserText("Dave Örsted")])
        #expect(byId.map(\.user) == [dave])
        #expect(leftMember.isEmpty)
        await store.close()
    }

    /// People search merges local members with the server's directory by user ID, labels each source, and a typed
    /// user ID nobody shares a room with still yields that user through the profile lookup; a directory failure
    /// leaves the local results and is reported once.
    @Test func peopleMergeLocalDirectoryAndProfileByUserId() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("crew")
        let frank = TestIDs.user("@frank:fabric.test")
        let gina = TestIDs.user("@gina:remote.test")
        let stranger = TestIDs.user("@stranger:remote.test")
        try await store.setRoom(room, own: .joined, members: [TestMember(user: frank, membership: "join", displayName: "Frank")])
        let server = FakePeopleServer(directory: [DirectoryPerson(user: frank, displayName: UserText("Frank")), DirectoryPerson(user: gina, displayName: nil)])
        let search = PeopleSearch(directory: DirectorySearch(readers: store.readers, damage: RecordingDamage()), server: server)

        // Act
        let merged = try await search.people(matching: UserText("frank"))
        let byId = try await search.people(matching: UserText(stranger.rawValue))
        server.failDirectory()
        let failing = try await search.people(matching: UserText("frank"))

        // Assert
        #expect(merged.people.map(\.user) == [frank, gina])
        #expect(merged.people.map(\.source) == [.localAndDirectory, .directory])
        #expect(byId.people.last?.user == stranger)
        #expect(byId.people.last?.displayName == UserText("Stranger"))
        #expect(byId.people.last?.source == .profile)
        #expect(failing.people.map(\.user) == [frank])
        #expect(failing.serverFailure == .failed(.serverTransient))
        await store.close()
    }
}

/// A server side of people search whose answers a test sets.
final class FakePeopleServer: PeopleDirectorySource {
    /// The directory's people.
    private let directory: [DirectoryPerson]
    /// Whether directory searches fail.
    private let failing = Mutex(false)

    /// A server with `directory`.
    init(directory: [DirectoryPerson]) {
        self.directory = directory
    }

    /// Makes later directory searches fail.
    func failDirectory() {
        failing.withLock { $0 = true }
    }

    /// The directory people, or a transient failure.
    func searchDirectory(_ term: UserText, limit: Int) async throws(PeopleDirectoryFailure) -> [DirectoryPerson] {
        if failing.withLock({ $0 }) {
            throw .failed(.serverTransient)
        }
        return directory
    }

    /// Every user exists and is called "Stranger".
    func profile(of user: UserId) async -> ProfileLookup {
        .found(UserText("Stranger"))
    }
}

import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// People search under a program's grant (agent access 4.10, 15.7): only the local people the grant's contacts keep
/// are listed as the account's own; the server's user directory and a typed full ID's profile answer as the server does.
@Suite(.serialized, .scratchDirectory)
struct PeopleContactsTests {
    /// Ben is in the store's people but the grant does not keep him (he shares only hidden conversations): by name he
    /// is absent while the server's directory does not list him, and listed as `directory` once it does; by full ID he
    /// is the typed ID's `profile`. Carol, kept, is the account's own (and the server's too). Under `everyone` Ben is
    /// local, today's answer. Mistakes caught: the filter removed (Ben listed as local), the filter applied to the
    /// server's answers too (Ben not listed as `directory`).
    @Test func localPeopleFollowTheContactsAndTheServerAnswersAsItDoes() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let ben = TestIDs.user("@ben:fabric.test")
        let carol = TestIDs.user("@carol:fabric.test")
        try await store.setRoom(
            TestIDs.room("team"), own: .joined,
            members: [
                TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice"),
                TestMember(user: ben, membership: "join", displayName: "Ben Bright"),
                TestMember(user: carol, membership: "join", displayName: "Carol Bright"),
            ])
        _ = try await store.drain()
        let directory = DirectorySearch(readers: store.readers, damage: RecordingDamage())
        let withoutBen = PeopleContacts { people in Set(people).subtracting([ben]) }
        let silent = FakePeopleServer(directory: [])
        let listing = FakePeopleServer(directory: [DirectoryPerson(user: ben, displayName: UserText("Ben Bright")), DirectoryPerson(user: carol, displayName: nil)])

        // Act
        let unlisted = try await PeopleSearch(directory: directory, server: silent, contacts: withoutBen).people(matching: UserText("bright"))
        let early = Mutex<[[PersonResult]]>([])
        let listed = try await PeopleSearch(directory: directory, server: listing, contacts: withoutBen).people(matching: UserText("bright")) { people in
            early.withLock { $0.append(people) }
        }
        let typed = try await PeopleSearch(directory: directory, server: silent, contacts: withoutBen).people(matching: UserText(ben.rawValue))
        let everyone = try await PeopleSearch(directory: directory, server: silent).people(matching: UserText("bright"))
        await store.close()

        // Assert
        #expect(unlisted.people.map(\.user) == [carol])
        #expect(early.withLock { $0.map { $0.map(\.user) } } == [[carol]])
        #expect(listed.people.map(\.user) == [carol, ben])
        #expect(listed.people.map(\.source) == [.localAndDirectory, .directory])
        #expect(typed.people.map(\.user) == [ben])
        #expect(typed.people.map(\.source) == [.profile])
        #expect(Set(everyone.people.map(\.user)) == [ben, carol])
        #expect(everyone.people.allSatisfy { $0.source == .local })
    }
}

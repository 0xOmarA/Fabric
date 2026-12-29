import FabricCore
import FabricTestScratchTesting
import Testing

@testable import FabricPresentation
@testable import FabricSearch

/// The homeserver's people as search lists them (M17, M26). Each test names the mistake it fails on.
@Suite(.scratchDirectory)
struct SearchPeopleDirectoryTests {
    @Test func aResultShowsTheRoomNameThatMatchedTheSearch() throws {
        let user = try UserId("@editor:example.org")
        let person = LocalPerson(user: user, displayNames: [UserText("Evening crew"), UserText("Nadia Martínez")])
        #expect(person.searchPerson(matching: "martin NAD") == SearchPerson(user: user, name: "Nadia Martínez"))
        #expect(person.searchPerson(matching: "crew") == SearchPerson(user: user, name: "Evening crew"))
    }

    /// Mistake: listing whoever the homeserver's directory answered. It matches anywhere in the whole user ID, its
    /// server name included, so on `localhost` "c" answered Bob Jarvis (row H5 on the rebuilt UI, 2026-11-23): people
    /// are listed only when a word of their name, or of their user ID's local part, begins with each typed word.
    @Test func onlyPeopleAWordOfWhoseNameBeginsWithTheTextAreListed() async throws {
        let store = try await PresentationStore.make()
        let bob = try UserId("@bob:localhost")
        let carla = try UserId("@cmoss:localhost")
        let unnamed = try UserId("@cedric:localhost")
        let directory = AnsweringDirectory(people: [
            DirectoryPerson(user: bob, displayName: UserText("Bob Jarvis")), DirectoryPerson(user: carla, displayName: UserText("Carla Moss")),
            DirectoryPerson(user: unnamed, displayName: nil),
        ])
        let people = AccountSearchPeople(directory: DirectorySearch(readers: store.readers, damage: IgnoredDamage()), server: directory)

        let c = await people.directory(matching: "c")
        let mo = await people.directory(matching: "mo")
        let typedID = await people.directory(matching: "@bob:loc")
        await store.release()

        #expect(c?.map(\.user) == [carla, unnamed])
        #expect(mo?.map(\.user) == [carla])
        #expect(typedID?.map(\.user) == [bob])
    }
}

/// A homeserver directory that answers every search with the same people, as one that matches the server name would.
struct AnsweringDirectory: PeopleDirectorySource {
    /// The people every search answers.
    let people: [DirectoryPerson]

    /// Every person, whatever was searched.
    func searchDirectory(_ term: UserText, limit: Int) async throws(PeopleDirectoryFailure) -> [DirectoryPerson] {
        people
    }

    /// Not asked here.
    func profile(of user: UserId) async -> ProfileLookup {
        .notFound
    }
}

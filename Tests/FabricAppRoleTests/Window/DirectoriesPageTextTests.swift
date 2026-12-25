@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricUI
import Testing

/// What the Directories page lists: Rooms' narrowing and meta line, and People's merge.
@MainActor
struct DirectoriesPageTextTests {
    @Test func aSpaceOffersOnlyAnUnambiguousExactMatchOutsideItsDirectory() throws {
        let first = try Self.room("!first:fabric.test", name: "Winter proofs")
        let other = try Self.room("!other:fabric.test", name: "Winter proofs")
        let scoped = DirectoryMembership(joined: [first], rooms: [])
        #expect(scoped.outsideMatch(named: " winter PROOFS ")?.id == first.id)
        #expect(scoped.outsideMatch(named: "winter") == nil)
        #expect(DirectoryMembership(joined: [first], rooms: [first.id]).outsideMatch(named: "Winter proofs") == nil)
        #expect(DirectoryMembership(joined: [first, other], rooms: []).outsideMatch(named: "Winter proofs") == nil)
        #expect(DirectoryMembership(joined: [first]).outsideMatch(named: "Winter proofs") == nil)
    }

    /// Each typed word must appear in the room's name, address or topic, case and accents aside; the order holds.
    @Test func roomsNarrowToEveryTypedWord() throws {
        let rooms = try [
            Self.room("!a:fabric.test", name: "Climbing Club", topic: "Weekend crags"),
            Self.room("!b:fabric.test", name: "Café Owners", alias: "#cafe:fabric.test"),
            Self.room("!c:fabric.test", name: nil, topic: "Bouldering at the club"),
        ]

        let club = DirectoriesRoomText.filtered(rooms, by: "CLUB").map(\.id.rawValue)
        let cafe = DirectoriesRoomText.filtered(rooms, by: "cafe").map(\.id.rawValue)
        let both = DirectoriesRoomText.filtered(rooms, by: "club weekend").map(\.id.rawValue)
        let none = DirectoriesRoomText.filtered(rooms, by: "zzz")
        let blank = DirectoriesRoomText.filtered(rooms, by: "  ").count

        #expect(club == ["!a:fabric.test", "!c:fabric.test"])
        #expect(cafe == ["!b:fabric.test"])
        #expect(both == ["!a:fabric.test"])
        #expect(none.isEmpty)
        #expect(blank == 3)
    }

    /// The meta line reads the standing, the members and the topic on one line; the name falls back to the address,
    /// then the ID.
    @Test func aRowReadsItsNameMembersAndTopic() throws {
        let topical = try Self.room("!a:fabric.test", name: "Lounge", topic: "Open chat\nall day", members: 1204)
        let bare = try Self.room("!b:fabric.test", name: nil, alias: "#bare:fabric.test", members: 1)
        let unnamed = try Self.room("!c:fabric.test", name: nil, members: 2)

        let detail = DirectoriesRoomText.detail(of: topical)
        let standing = DirectoriesRoomText.detail(of: bare, caption: "Request sent")
        let names = [topical, bare, unnamed].map { $0.displayName.revealForDisplay() }

        #expect(detail == "1,204 members  ·  Open chat all day")
        #expect(standing == "Request sent  ·  1 member")
        #expect(names == ["Lounge", "#bare:fabric.test", "!c:fabric.test"])
    }

    /// The own card leads when it matches, each person shows once, and a known person without a photo takes the server's.
    @Test func peopleMergeOwnKnownAndServerOnce() throws {
        let own = try SearchPerson(user: UserId("@me:fabric.test"), name: "Omar Abdulla")
        let ada = try SearchPerson(user: UserId("@ada:fabric.test"), name: "Ada")
        let photo = try MxcUri("mxc://fabric.test/ada")
        let serverAda = try SearchPerson(user: UserId("@ada:fabric.test"), name: "Ada L.", photo: photo)
        let bob = try SearchPerson(user: UserId("@bob:fabric.test"), name: "Bob")

        let everyone = DirectoriesPeople.merge(own: own, known: [ada], directory: [serverAda, bob], text: "")
        let searched = DirectoriesPeople.merge(own: own, known: [ada], directory: [bob], text: "ada")
        let byLocalPart = DirectoriesPeople.merge(own: own, known: [], directory: [], text: "me")

        #expect(everyone.map(\.user.rawValue) == ["@me:fabric.test", "@ada:fabric.test", "@bob:fabric.test"])
        #expect(everyone[1].name == "Ada" && everyone[1].photo == photo)
        #expect(searched.map(\.user.rawValue) == ["@ada:fabric.test", "@bob:fabric.test"])
        #expect(byLocalPart.map(\.user.rawValue) == ["@me:fabric.test"])
    }

    /// Photos already available locally are present in the first set of search results.
    @Test func peopleKeepLocalPhotosBeforeDirectorySearchReturns() throws {
        let own = try SearchPerson(user: UserId("@ada:fabric.test"), name: "Ada", photo: MxcUri("mxc://fabric.test/ada-profile"))
        let ownMember = SearchPerson(user: own.user, name: own.name)
        let peer = try SearchPerson(user: UserId("@bob:fabric.test"), name: "Bob", photo: MxcUri("mxc://fabric.test/bob"))

        let found = DirectoriesPeople.merge(own: own, known: [ownMember, peer], directory: [], text: "")

        #expect(found.map(\.photo) == [own.photo, peer.photo])
    }

    /// Joined rooms lead by name, the directory's others keep its order, and a room in both shows once, as listed.
    @Test func joinedRoomsLeadByNameThenTheDirectory() throws {
        let reference = try Self.room("!ref:fabric.test", name: "design-reference", members: 1)
        let storedLounge = try Self.room("!lounge:fabric.test", name: "Lounge", members: 2)
        let listedLounge = try Self.room("!lounge:fabric.test", name: "Lounge", topic: "Open chat", members: 9)
        let zoo = try Self.room("!zoo:fabric.test", name: "Zoo")
        let art = try Self.room("!art:fabric.test", name: "Art")

        let merged = DirectoriesRoomText.merged(joined: [storedLounge, reference], directory: [zoo, listedLounge, art])
        let recent = DirectoriesRoomText.merged(joined: [listedLounge], directory: [storedLounge])

        #expect(merged.map(\.id.rawValue) == ["!ref:fabric.test", "!lounge:fabric.test", "!zoo:fabric.test", "!art:fabric.test"])
        #expect(merged[1].joinedMembers == 2)
        #expect(recent.first?.joinedMembers == 9)
    }

    @Test func broadeningARoomSearchRestoresOrderWithNewerDetails() throws {
        let art = try Self.room("!art:fabric.test", name: "Art")
        let club = try Self.room("!gallery:fabric.test", name: "Art club", members: 3)
        let growing = try Self.room("!gallery:fabric.test", name: "Art club", members: 4)
        let new = try Self.room("!gallery2:fabric.test", name: "Art club planning")

        let restored = DirectoriesRoomText.refresh([art, club], with: [growing, new])

        #expect(restored == [art, growing, new])
    }

    /// The membership and room type menus narrow the rooms, and the sort orders them by name or members, equal ones
    /// keeping their order; the recommended order is the given one.
    @Test func roomsNarrowByMembershipAndTypeAndSortByNameOrMembers() throws {
        let lounge = try Self.room("!a:fabric.test", name: "lounge", members: 5)
        let bunker = try Self.room("!b:fabric.test", name: "Bunker", members: 12, rule: .invite)
        let attic = try Self.room("!c:fabric.test", name: "attic", members: 5)
        let rooms = [lounge, bunker, attic]
        let joined: (RoomPreviewSummary) -> Bool = { $0.id == lounge.id || $0.id == bunker.id }
        func ids(_ change: (inout DirectoriesRoomFilter) -> Void) -> [String] {
            var filter = DirectoriesRoomFilter()
            change(&filter)
            return filter.apply(to: rooms, joined: joined).map(\.id.rawValue)
        }

        let all = ids { _ in }
        let member = ids { $0.membership = .joined }
        let other = ids { $0.membership = .notJoined }
        let open = ids { $0.kind = .publicRooms }
        let locked = ids { $0.kind = .privateRooms }
        let lockedOther = ids { $0.kind = .privateRooms; $0.membership = .notJoined }
        let aToZ = ids { $0.order = .aToZ }
        let zToA = ids { $0.order = .zToA }
        let most = ids { $0.order = .mostMembers }
        let fewest = ids { $0.order = .fewestMembers }

        #expect(all == ["!a:fabric.test", "!b:fabric.test", "!c:fabric.test"])
        #expect(member == ["!a:fabric.test", "!b:fabric.test"])
        #expect(other == ["!c:fabric.test"])
        #expect(open == ["!a:fabric.test", "!c:fabric.test"])
        #expect(locked == ["!b:fabric.test"])
        #expect(lockedOther.isEmpty)
        #expect(aToZ == ["!c:fabric.test", "!b:fabric.test", "!a:fabric.test"])
        #expect(zToA == ["!a:fabric.test", "!b:fabric.test", "!c:fabric.test"])
        #expect(most == ["!b:fabric.test", "!a:fabric.test", "!c:fabric.test"])
        #expect(fewest == ["!a:fabric.test", "!c:fabric.test", "!b:fabric.test"])
        #expect(!DirectoriesRoomFilter().narrows)
    }

    private static func room(
        _ id: String, name: String?, alias: String? = nil, topic: String? = nil, members: Int = 3, rule: JoinRule? = nil
    ) throws -> RoomPreviewSummary {
        RoomPreviewSummary(
            id: try RoomId(id), name: name.map { UserText($0) }, topic: topic.map { UserText($0) }, alias: try alias.map { try RoomAlias($0) },
            joinedMembers: Int64(members), worldReadable: false, joinRule: rule)
    }
}

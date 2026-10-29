import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import Foundation
import Synchronization
import Testing

/// The directory list, the server field, policy tiles, emote suggestions and the profile's shared rooms (ES 1.8.1,
/// DC 9.9): what each shows from the values the readers hand it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DirectoryPresentationTests {
    /// A directory room with the given fields.
    private static func room(
        _ id: String, name: String?, alias: String? = nil, topic: String? = nil, type: String? = nil, worldReadable: Bool = false
    ) throws -> PublicRoom {
        PublicRoom(
            id: try RoomId(id), name: name.map(UserText.init), topic: topic.map(UserText.init), alias: try alias.map { try RoomAlias($0) }, joinedMembers: 12,
            worldReadable: worldReadable, guestsCanJoin: false, avatar: nil, joinRule: .public, roomType: type)
    }

    /// A row is titled by the name, else the address, else the room ID; an empty name or topic counts as none; a space
    /// is a space and a world-readable room can be previewed.
    @Test func rowsTitleByNameThenAddressThenIdAndMarkSpacesAndPreviews() throws {
        // Arrange
        let rooms = [
            try Self.room("!a:example.org", name: "Swift", alias: "#swift:example.org", topic: "Talk"),
            try Self.room("!b:example.org", name: "", alias: "#bee:example.org", topic: ""),
            try Self.room("!c:example.org", name: nil),
            try Self.room("!d:example.org", name: "Hub", type: "m.space", worldReadable: true),
            try Self.room("!e:example.org", name: "Odd", type: "org.example.odd"),
        ]

        // Act
        let rows = rooms.map { PublicRoomRow($0, locale: Locale(identifier: "en_US")) }

        // Assert
        #expect(rows.map(\.title) == [.plain(UserText("Swift")), .plain(UserText("#bee:example.org")), .plain(UserText("!c:example.org")), .plain(UserText("Hub")), .plain(UserText("Odd"))])
        #expect(rows.map(\.topic) == [UserText("Talk"), nil, nil, nil, nil])
        #expect(rows.map(\.kind) == [.room, .room, .room, .space, .other("org.example.odd")])
        #expect(rows.map(\.previewable) == [false, false, false, true, false])
        #expect(rows.map(\.joinedMembers) == [12, 12, 12, 12, 12])
    }

    /// The server field reads a bare name, drops a scheme and a path, keeps the case and the port, treats an empty
    /// field as the user's own server and refuses what is not a server name.
    @Test func serverFieldAcceptsServerNamesAndRefusesTheRest() throws {
        // Arrange
        let texts = ["", "   ", "matrix.org", " https://matrix.org/ ", "http://Example.ORG/path/x", "matrix.org:8448", "[2001:db8::1]:8448", "#swift:matrix.org", "has space.org", "://", "@bob:matrix.org"]

        // Act
        let inputs = texts.map(DirectoryServerInput.init)

        // Assert
        #expect(
            inputs == [
                .ownServer, .ownServer, .server(try ServerName("matrix.org")), .server(try ServerName("matrix.org")), .server(try ServerName("Example.ORG")),
                .server(try ServerName("matrix.org:8448")), .server(try ServerName("[2001:db8::1]:8448")), .invalid, .invalid, .invalid, .invalid,
            ])
    }

    /// A rule shows its entity pattern, what the list recommends and why; an unknown recommendation is kept as it
    /// was written; an empty reason is no reason.
    @Test func policyRuleTilesShowEntityRecommendationAndReason() throws {
        // Arrange
        let ban = try JSONDocument.parse(Array(#"{"entity":"@spam*:evil.example","recommendation":"m.ban","reason":"spam waves"}"#.utf8)).root
        let takedown = try JSONDocument.parse(Array(#"{"entity":"evil.example","recommendation":"m.takedown","reason":""}"#.utf8)).root
        let odd = try JSONDocument.parse(Array(#"{"entity":"!room:evil.example","recommendation":"org.example.shadowban"}"#.utf8)).root

        // Act
        let tiles = [
            ModerationPolicyTile.of(.user, content: ban), ModerationPolicyTile.of(.server, content: takedown), ModerationPolicyTile.of(.room, content: odd),
        ]

        // Assert
        #expect(
            tiles == [
                .rule(ModerationPolicyTile(target: .user, entity: UserText("@spam*:evil.example"), recommendation: .ban, reason: UserText("spam waves"))),
                .rule(ModerationPolicyTile(target: .server, entity: UserText("evil.example"), recommendation: .takedown, reason: nil)),
                .rule(ModerationPolicyTile(target: .room, entity: UserText("!room:evil.example"), recommendation: .other("org.example.shadowban"), reason: nil)),
            ])
    }

    /// A rule with no entity (the empty content that removes a rule) is a removal, not a rule that bans everyone.
    @Test func emptyRuleContentIsARemovalAndNotAMatchAllRule() throws {
        // Arrange
        let empty = try JSONDocument.parse(Array("{}".utf8)).root
        let blank = try JSONDocument.parse(Array(#"{"entity":"","recommendation":"m.ban"}"#.utf8)).root

        // Act
        let outcomes = [ModerationPolicyTile.of(.user, content: empty), ModerationPolicyTile.of(.user, content: blank)]

        // Assert
        #expect(outcomes == [.removed, .removed])
    }

    /// A tile's entity is a glob over identifiers: a pattern on user IDs matches the users it names and nobody else.
    @Test func policyTileMatchesIdentifiersByItsGlob() {
        // Arrange
        let tile = ModerationPolicyTile(target: .user, entity: UserText("@spam*:evil.example"), recommendation: .ban, reason: nil)

        // Act
        let matches = ["@spam1:evil.example", "@spam:evil.example", "@spam1:good.example", "@ham:evil.example"].map(tile.matches)

        // Assert
        #expect(matches == [true, true, false, false])
    }

    /// Typing after the colon finds shortcodes by prefix ignoring case, in pack priority; the same shortcode in two
    /// packs is offered twice, each with its pack's slug; a pack that does not offer the usage is skipped and a
    /// malformed shortcode is offered, marked.
    @Test func emoteSuggestionsDisambiguateSharedShortcodesAndMarkMalformedOnes() throws {
        // Arrange
        let cats = Self.pack("cats", name: "My Cats!", usage: nil, ["cat_wave", "Cat-Sit", "dog"])
        let more = Self.pack("more", name: "More  Cats", usage: nil, ["cat_wave", "cat wave"])
        let stickers = Self.pack("stickers", name: "Stickers", usage: [.sticker], ["catsticker"])

        // Act
        let found = ImagePackSuggestions.matching("CAT", in: [cats, more, stickers], as: .emoticon)
        let stickerFound = ImagePackSuggestions.matching("cat", in: [cats, more, stickers], as: .sticker)

        // Assert
        #expect(found.map(\.displayText) == ["cat_wave/my_cats", "Cat-Sit", "cat_wave/more_cats", "cat wave"])
        #expect(found.map(\.wellFormed) == [true, true, true, false])
        #expect(found.map(\.pack.stateKey) == ["cats", "cats", "more", "more"])
        #expect(stickerFound.map(\.displayText) == ["cat_wave/my_cats", "Cat-Sit", "cat_wave/more_cats", "cat wave", "catsticker"])
    }

    /// One query never returns more than the limit, and a shortcode follows the grammar only with one to a hundred
    /// bytes of letters, digits, hyphens and underscores.
    @Test func emoteSuggestionsAreCappedAndShortcodeGrammarIsStrict() {
        // Arrange
        let many = Self.pack("many", name: "Many", usage: nil, (0..<80).map { "e\($0)" })
        let grammar = ["a", "A-z_9", String(repeating: "x", count: 100), String(repeating: "x", count: 101), "", "a b", "a:b", "a/b", "é"]

        // Act
        let found = ImagePackSuggestions.matching("e", in: [many], as: .emoticon)
        let verdicts = grammar.map(ImagePackSuggestions.isWellFormed)

        // Assert
        #expect(found.count == ImagePackSuggestions.limit)
        #expect(verdicts == [true, true, true, false, false, false, false, false, false])
    }

    /// The shared rooms of a profile: the store's rooms are listed before the server answers; the server's pages
    /// then complete them, every row shown keeping its place (a store room the server lists stays where it is, CR-W14-21)
    /// and the server's new rooms following; a next page extends the list.
    @Test func sharedRoomsShowLocalFirstThenMergeServerPages() async throws {
        // Arrange
        let local = try RoomId("!local:example.org")
        let both = try RoomId("!both:example.org")
        let remoteOne = try RoomId("!remote1:example.org")
        let remoteTwo = try RoomId("!remote2:example.org")
        let source = ScriptedMutualRooms(
            local: [local, both],
            pages: [nil: MutualRoomsPage(rooms: [both, remoteOne], total: 4, next: "p2"), "p2": MutualRoomsPage(rooms: [remoteTwo], total: 4, next: nil)])
        let model = MutualRoomsModel(user: try UserId("@alice:example.org"), source: source)

        // Act
        model.load()
        await untilChanged({ model.state.label }, from: "idle")
        await untilChanged({ model.state.label }, from: "loading")
        let firstPage = model.state.label
        model.loadMore()
        await untilChanged({ model.state.label }, from: firstPage)
        await untilChanged({ model.state.label }, from: "loadingMore")

        // Assert
        #expect(firstPage == "more:!local:example.org,!both:example.org,!remote1:example.org")
        #expect(model.state.label == "complete:!local:example.org,!both:example.org,!remote1:example.org,!remote2:example.org")
    }

    /// A server that cannot answer leaves the local list in place and says so, so the profile never shows less than
    /// the store knows.
    @Test func unreachableServerKeepsTheLocalSharedRooms() async throws {
        // Arrange
        let local = try RoomId("!local:example.org")
        let source = ScriptedMutualRooms(local: [local], pages: [:])
        let model = MutualRoomsModel(user: try UserId("@alice:example.org"), source: source)

        // Act
        model.load()
        await untilChanged({ model.state.label }, from: "idle")
        await untilChanged({ model.state.label }, from: "loading")

        // Assert
        #expect(model.state.label == "unavailable(notFound):!local:example.org")
    }
}

/// Pack construction for the suggestion tests.
extension DirectoryPresentationTests {
    /// A pack with the given shortcodes.
    fileprivate static func pack(_ key: String, name: String, usage: [ImagePackUsage]?, _ shortcodes: [String]) -> ImagePack {
        ImagePack(
            id: ImagePackID(room: try! RoomId("!packs:example.org"), stateKey: key), source: .thisRoom, name: .declared(UserText(name)), attribution: nil, avatar: nil,
            usage: usage, images: shortcodes.map { ImagePackImage(shortcode: $0, url: try! MxcUri("mxc://example.org/\(key)")) })
    }
}

/// What the shared-rooms model shows, as a word with the rooms.
extension MutualRoomsState {
    /// The word for the state.
    var label: String {
        switch self {
        case .idle: return "idle"
        case .shown(let list):
            let rooms = list.rooms.map(\.room.rawValue).joined(separator: ",")
            switch list.server {
            case .loading(let total): return total == nil ? "loading" : "loadingMore"
            case .complete: return "complete:\(rooms)"
            case .more: return "more:\(rooms)"
            case .unavailable(let failure): return "unavailable(\(failure.word)):\(rooms)"
            case .notServed: return "notServed:\(rooms)"
            }
        }
    }
}

/// A shared-rooms source scripted with the local rooms and the server's pages by token.
final class ScriptedMutualRooms: MutualRoomsSource {
    /// The rooms the store shows.
    private let local: [RoomId]
    /// The server's pages by the token that asks for them, `nil` for the first.
    private let pages: [String?: MutualRoomsPage]

    /// A source of `local` rooms and `pages`.
    init(local: [RoomId], pages: [String?: MutualRoomsPage]) {
        self.local = local
        self.pages = pages
    }

    /// The scripted local rooms, a complete list.
    func local(with user: UserId) async throws(StoreFailure) -> MutualLocalRooms {
        MutualLocalRooms(rooms: local, coverage: .complete)
    }

    /// The scripted page, or `M_NOT_FOUND` for a token nobody scripted.
    func server(with user: UserId, from: String?) async throws(NetworkFailure) -> MutualRoomsRead {
        guard let page = pages[from] else {
            throw .rejected(.notFound, status: 404)
        }
        return .page(page)
    }
}

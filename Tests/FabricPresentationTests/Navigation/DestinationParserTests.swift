import FabricAPI
import FabricCore
import FabricPresentation
import FabricRichText
import Testing

/// Clicked links into destinations (ES 1.8.2): matrix.to permalinks and `matrix:` URIs through FabricRichText's one
/// parser; web links opened by the system; everything else refused. Weaker oracle: the expected targets follow the
/// spec's URI appendix, which no counterpart renders.
@Suite
struct DestinationParserTests {
    /// The account the links are clicked in.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// A matrix.to event permalink and an alias permalink become membership-aware links with their routing servers, a
    /// `matrix:` user URI opens the profile and one with `action=chat` the direct chat, `action=join` marks a room link and
    /// is ignored on an event link (DESIGN 3.15), an alias event permalink is a link whose alias the window resolves
    /// first, a web link is external, and a `javascript:` link and text with two links are refused.
    @Test func linksResolveToMembershipAwareLinksByTheSpecURIForms() throws {
        // Arrange
        let room = try RoomId("!room:example.org")
        let event = try EventId("$event")
        let alias = try RoomAlias("#lounge:example.org")
        let server = try ServerName("example.org")
        let alice = try UserId("@alice:example.org")

        // Act
        let permalink = DestinationParser.resolve("https://matrix.to/#/!room:example.org/$event?via=example.org", in: Self.account)
        let user = DestinationParser.resolve("matrix:u/alice:example.org", in: Self.account)
        let chat = DestinationParser.resolve("matrix:u/alice:example.org?action=chat", in: Self.account)
        let join = DestinationParser.resolve("matrix:roomid/room:example.org?via=example.org&action=join", in: Self.account)
        let eventJoin = DestinationParser.resolve("matrix:roomid/room:example.org/e/event?via=example.org&action=join", in: Self.account)
        let aliased = DestinationParser.resolve("https://matrix.to/#/%23lounge:example.org?via=example.org", in: Self.account)
        let aliasedEvent = DestinationParser.resolve("https://matrix.to/#/%23lounge:example.org/$event", in: Self.account)
        let web = DestinationParser.resolve("https://example.org/page", in: Self.account)
        let script = DestinationParser.resolve("javascript:alert(1)", in: Self.account)
        let two = DestinationParser.resolve("https://a.example https://b.example", in: Self.account)

        // Assert
        #expect(permalink == .destination(.link(Self.account, RoomLink(room: .room(room), event: event, via: [server], intent: .open))))
        #expect(user == .destination(.user(Self.account, alice)))
        #expect(chat == .destination(.chat(Self.account, alice)))
        #expect(join == .destination(.link(Self.account, RoomLink(room: .room(room), event: nil, via: [server], intent: .join))))
        #expect(eventJoin == .destination(.link(Self.account, RoomLink(room: .room(room), event: event, via: [server], intent: .open))))
        #expect(aliased == .destination(.link(Self.account, RoomLink(room: .alias(alias), event: nil, via: [server], intent: .open))))
        #expect(aliasedEvent == .destination(.link(Self.account, RoomLink(room: .alias(alias), event: event, via: [], intent: .open))))
        #expect(web == .external(try LinkURL("https://example.org/page")))
        #expect(script == .unsupported)
        #expect(two == .unsupported)
    }

    /// One pill target and the destination it opens.
    struct PillCase: Sendable, CustomTestStringConvertible {
        /// The pill's link.
        let link: String
        /// The expected destination.
        let expected: LinkResolution

        /// The link, as the argument label.
        var testDescription: String { link }
    }

    /// The pills of a message (`resolve(MentionTarget)`): a room-ID event keeps its `via` and its event, a room-ID room
    /// keeps its `via`, an alias room and a user open by their kind, and `@room` opens nothing.
    @Test(arguments: [
        PillCase(
            link: "https://matrix.to/#/!r:a.example/$ev?via=b.example&via=c.example",
            expected: .destination(
                .link(DestinationParserTests.account, RoomLink(room: .room(try! RoomId("!r:a.example")), event: try! EventId("$ev"), via: [try! ServerName("b.example"), try! ServerName("c.example")], intent: .open)))),
        PillCase(
            link: "https://matrix.to/#/!opaqueVersion12Room?via=b.example",
            expected: .destination(.link(DestinationParserTests.account, RoomLink(room: .room(try! RoomId("!opaqueVersion12Room")), event: nil, via: [try! ServerName("b.example")], intent: .open)))),
        PillCase(
            link: "https://matrix.to/#/%23plans:a.example",
            expected: .destination(.link(DestinationParserTests.account, RoomLink(room: .alias(try! RoomAlias("#plans:a.example")), event: nil, via: [], intent: .open)))),
        PillCase(link: "https://matrix.to/#/@bob:a.example", expected: .destination(.user(DestinationParserTests.account, try! UserId("@bob:a.example")))),
    ])
    func pillTargetsKeepTheirViaAndEvent(_ pill: PillCase) throws {
        // Arrange
        let target = try #require(MentionTarget.fromLink(pill.link))

        // Act
        let resolution = DestinationParser.resolve(target, in: Self.account)

        // Assert
        #expect(resolution == pill.expected)
        #expect(DestinationParser.resolve(.roomNotification, in: Self.account) == .unsupported)
    }
}

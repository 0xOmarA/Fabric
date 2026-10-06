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

    /// A matrix.to event permalink opens the event in the main timeline, a `matrix:` user URI opens the profile, an
    /// alias permalink with routing servers opens the room by alias, an alias event permalink waits for the alias, a
    /// web link is external, and a `javascript:` link and text with two links are refused.
    @Test func linksResolveToDestinationsByTheSpecURIForms() throws {
        // Arrange
        let room = try RoomId("!room:example.org")
        let event = try EventId("$event")
        let alias = try RoomAlias("#lounge:example.org")
        let server = try ServerName("example.org")

        // Act
        let permalink = DestinationParser.resolve("https://matrix.to/#/!room:example.org/$event?via=example.org", in: Self.account)
        let user = DestinationParser.resolve("matrix:u/alice:example.org", in: Self.account)
        let aliased = DestinationParser.resolve("https://matrix.to/#/%23lounge:example.org?via=example.org", in: Self.account)
        let aliasedEvent = DestinationParser.resolve("https://matrix.to/#/%23lounge:example.org/$event", in: Self.account)
        let web = DestinationParser.resolve("https://example.org/page", in: Self.account)
        let script = DestinationParser.resolve("javascript:alert(1)", in: Self.account)
        let two = DestinationParser.resolve("https://a.example https://b.example", in: Self.account)

        // Assert
        #expect(permalink == .destination(.event(Self.account, room, event, .main)))
        #expect(user == .destination(.user(Self.account, try UserId("@alice:example.org"))))
        #expect(aliased == .destination(.room(Self.account, .alias(alias), via: [server])))
        #expect(aliasedEvent == .aliasedEvent(Self.account, alias, event, via: []))
        #expect(web == .external(try LinkURL("https://example.org/page")))
        #expect(script == .unsupported)
        #expect(two == .unsupported)
    }
}

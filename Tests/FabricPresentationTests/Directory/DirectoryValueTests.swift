import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricSync
import Testing

/// Policy tiles and emote suggestions derived from the directory data.
@Suite
struct DirectoryValueTests {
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
}

/// Pack construction for the suggestion tests.
extension DirectoryValueTests {
    /// A pack with the given shortcodes.
    fileprivate static func pack(_ key: String, name: String, usage: [ImagePackUsage]?, _ shortcodes: [String]) -> ImagePack {
        ImagePack(
            id: ImagePackID(room: try! RoomId("!packs:example.org"), stateKey: key), source: .thisRoom, name: .declared(UserText(name)), attribution: nil, avatar: nil,
            usage: usage, images: shortcodes.map { ImagePackImage(shortcode: $0, url: try! MxcUri("mxc://example.org/\(key)")) })
    }
}

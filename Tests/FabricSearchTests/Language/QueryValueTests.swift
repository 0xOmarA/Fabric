import FabricCore
import Foundation
import Testing

@testable import FabricSearch

/// Modifier values (search spec 2.2 and 2.3): people, conversations, `has:`, `hasmy:`, `is:`, `type:`, and the
/// modifiers Fabric does not have (Q13).
struct QueryValueTests {
    /// Q10, each form: `me` (without case), a user ID, `@local`, a quoted or bare display name; quotes make a
    /// name of anything. Fails if `from:"me"` reads as the account's user or `@alice` as a name.
    @Test func peopleValuesReadEveryForm() throws {
        // Arrange
        let texts = [
            "from:me", "from:ME", #"from:"me""#, "from:@alice:example.org", "from:@alice", #"from:"Ava Chen""#,
            "from:Ava", "with:@bob", "mentions:me", "from:@", "from:@:x", #"from:"@alice""#,
        ]

        // Act
        let filters = try texts.map { Clause.onlyFilter(of: try LanguageFixture.parse($0)) }

        // Assert
        #expect(filters == [
            .from(.me), .from(.me), .from(.name("me")), .from(.userID("@alice:example.org")), .from(.localpart("alice")),
            .from(.name("Ava Chen")), .from(.name("Ava")), .with(.localpart("bob")), .mentions(.me), .from(.name("@")),
            .from(.name("@:x")), .from(.name("@alice")),
        ])
    }

    /// Q11, each form: `#alias`, `#alias:server`, a room ID with or without a server, `@person`, a quoted or bare
    /// name. Fails if `in:@bob` is read as a conversation named "@bob" or `#a:server` loses its server.
    @Test func conversationValuesReadEveryForm() throws {
        // Arrange
        let texts = [
            "in:#design-review", "in:#design-review:example.org", "in:!abc:example.org", "in:!abc", "in:@bob",
            "in:@bob:example.org", #"in:"Design Review""#, "in:general", "in:#", ##"in:"#general""##,
        ]

        // Act
        let filters = try texts.map { Clause.onlyFilter(of: try LanguageFixture.parse($0)) }

        // Assert
        #expect(filters == [
            .inConversation(.alias("#design-review")), .inConversation(.alias("#design-review:example.org")),
            .inConversation(.roomID("!abc:example.org")), .inConversation(.roomID("!abc")),
            .inConversation(.direct(.localpart("bob"))), .inConversation(.direct(.userID("@bob:example.org"))),
            .inConversation(.name("Design Review")), .inConversation(.name("general")), .inConversation(.name("#")),
            .inConversation(.name("#general")),
        ])
    }

    /// 2.3's `has:` table, every value, without case; an emoji by shortcode or character (skin tone kept for the
    /// engine to fold); anything else unreadable, with its diagnostic. Fails if a value is missing or an unknown
    /// value is dropped instead of unresolved (Q6).
    @Test func hasValuesReadTheTable() throws {
        // Arrange
        let texts = [
            "has:link", "has:FILE", "has:image", "has:video", "has:audio", "has:poll", "has:location", "has:pin",
            "has:reaction", "has::eyes:", "has:👍", "has:👍🏽", "has:sparkles", "has:::",
        ]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries.map(Clause.onlyFilter) == [
            .has(.link), .has(.file), .has(.image), .has(.video), .has(.audio), .has(.poll), .has(.location), .has(.pin),
            .has(.reaction), .has(.emoji(.shortcode("eyes"))), .has(.emoji(.character("👍"))),
            .has(.emoji(.character("👍🏽"))), .has(.unreadable("sparkles")), .has(.unreadable("::")),
        ])
        #expect(LanguageFixture.kinds(queries[12]) == [.unreadableValue(.has)])
        #expect(queries[12].groups[0].clauses[0].body == .filter(.has(.unreadable("sparkles"))))
    }

    /// 2.3: `hasmy:` takes an emoji only; `is:` takes `thread` and `dm`; `type:` takes kinds and extension lists.
    /// Fails if `type:pdf,key` keeps one entry, `type:.PDF` keeps its dot or capitals, or `is:` drops an unknown
    /// value.
    @Test func hasmyIsAndTypeValues() throws {
        // Arrange
        let texts = [
            "hasmy::eyes:", "hasmy:link", "is:thread", "is:DM", "is:open", "type:pdfs", "type:pdf,key", "type:.PDF",
            "type:images,pdf,", "type:@@", "type:,",
        ]

        // Act
        let filters = try texts.map { Clause.onlyFilter(of: try LanguageFixture.parse($0)) }

        // Assert
        #expect(filters == [
            .hasMine(.emoji(.shortcode("eyes"))), .hasMine(.unreadable("link")), .state(.thread), .state(.dm),
            .state(.unreadable("open")), .fileType([.kind(.pdfs)]),
            .fileType([.fileExtension("pdf"), .fileExtension("key")]), .fileType([.fileExtension("pdf")]),
            .fileType([.kind(.images), .fileExtension("pdf")]), .fileType([.unreadable("@@")]), .fileType([.unreadable(",")]),
        ])
    }

    /// Q13: `to:`, `creator:`, `is:saved` and `has:star` are text, each with its hint for the panel, excluded or
    /// not. Fails if one becomes a filter (Fabric has no counterpart) or is dropped.
    @Test func modifiersFabricDoesNotHaveAreTextWithAHint() throws {
        // Arrange
        let text = "to:@bob creator:@ann is:saved has:STAR -to:me"

        // Act
        let query = try LanguageFixture.parse(text)

        // Assert
        #expect(query.meaning == [
            [Clause.word("to:@bob")], [Clause.word("creator:@ann")], [Clause.word("is:saved")], [Clause.word("has:STAR")],
            [Clause.word("to:me", excluded: true)],
        ])
        #expect(LanguageFixture.kinds(query) == [
            .unsupportedModifier(.to), .unsupportedModifier(.creator), .unsupportedModifier(.isSaved),
            .unsupportedModifier(.hasStar), .unsupportedModifier(.to),
        ])
    }

    /// Q6, S7: a person or conversation the directory does not know, a name several people share, and an
    /// unreadable value are unresolved, excluded or OR-ed ones too; a known one resolves, a space to its
    /// conversations. Fails if an unknown person's filter is dropped (the search would then return everyone's
    /// messages) or an ambiguous name picks one of its people.
    @Test func resolverMarksUnresolvedFilters() async throws {
        // Arrange
        let directory = try StandInSearchDirectory.sample()
        let query = try LanguageFixture.parse(
            #"from:@ann from:"Avva" from:"Ava Chen" in:Engineering in:Standup before:someday -from:@nobody in:@ann x OR with:me"#)

        // Act
        let resolved = await query.resolved(by: directory)

        // Assert
        let at = { (group: Int) in SearchClauseIndex(group: group, position: 0) }
        let person = StandInSearchDirectory.person
        let conversation = StandInSearchDirectory.conversation
        #expect(resolved.people[at(0)] == .person(try person("@ann:example.org", "Ann Lee")))
        #expect(resolved.people[at(1)] == .notFound)
        #expect(resolved.people[at(2)] == .ambiguous([try person("@ava:example.org", "Ava Chen"), try person("@ava.chen:other.org", "Ava Chen")]))
        #expect(resolved.conversations[at(3)] == .conversations([try conversation("!api:example.org", "API"), try conversation("!web:example.org", "Web")]))
        #expect(resolved.conversations[at(7)] == .conversations([try conversation("!dm-ann:example.org", "Ann Lee")]))
        #expect(resolved.people[SearchClauseIndex(group: 8, position: 1)] == .person(directory.me))
        #expect(resolved.unresolved == [at(1), at(2), at(4), at(5), at(6)])
        #expect(resolved.structured == nil)
    }

    /// Engine design 4.7 item 5: the reader's query holds each term as typed with whether it is a word or a
    /// beginning, phrases, exclusions, OR groups, people and conversations as IDs (a space as its conversations),
    /// repeated people joined (Q5), and dates as milliseconds with O2's bounds. Fails if a resolved value is lost,
    /// a star is lost, an exclusion moves, or a date bound includes its day.
    @Test func resolvedQueryBecomesTheReadersQuery() async throws {
        // Arrange
        let directory = try StandInSearchDirectory.sample()
        let query = try LanguageFixture.parse(
            #"Deploy* -"marketing report" budget OR finance from:@ann from:me -in:Engineering before:2026-11-16 has::eyes: hasmy:👍 is:thread type:pdf,images"#)

        // Act
        let structured = await query.resolved(by: directory).structured

        // Assert
        let ann = try UserId("@ann:example.org")
        let me = try UserId("@me:example.org")
        let rooms: Set<RoomId> = [try RoomId("!api:example.org"), try RoomId("!web:example.org")]
        let midnight = Int64(try LanguageFixture.instant("2026-11-16T00:00:00-08:00").timeIntervalSince1970 * 1_000)
        let condition = { (test: QueryTest) in QueryRequirement(anyOf: [QueryCondition(excluded: false, test: test)]) }
        #expect(structured?.requirements == [
            condition(.term("Deploy", beginning: true)),
            QueryRequirement(anyOf: [QueryCondition(excluded: true, test: .phrase("marketing report"))]),
            QueryRequirement(anyOf: [
                QueryCondition(excluded: false, test: .term("budget", beginning: false)),
                QueryCondition(excluded: false, test: .term("finance", beginning: false)),
            ]),
            QueryRequirement(anyOf: [QueryCondition(excluded: false, test: .sender(ann)), QueryCondition(excluded: false, test: .sender(me))]),
            QueryRequirement(anyOf: [QueryCondition(excluded: true, test: .conversation(rooms))]),
            condition(.time(notBefore: nil, before: midnight)),
            condition(.reaction(.shortcode("eyes"), mine: false)),
            condition(.reaction(.character("👍"), mine: true)),
            condition(.inThread),
            condition(.fileType([.fileExtension("pdf"), .kind(.images)])),
        ])
    }
}

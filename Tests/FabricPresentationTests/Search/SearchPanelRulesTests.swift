import FabricCore
import FabricPresentation
import FabricSearch
import Foundation
import Testing

/// The owner's order's suggestions panel as rules over plain inputs (DESIGN.md 3.6.8.2; spec S2 to
/// S9, Q13 to Q17, M17, R12, O6): what each state lists, in which order, and what choosing a row or chip writes. The
/// reading comes from the stand-in reader, the seam part F's parser takes over. Each test names the mistake it fails on.
@MainActor
struct SearchPanelRulesTests {
    /// The reader the window gives the panel: the query language's, as the results page reads the text.
    static let reader = SearchPanelQueryReader { QueryDateContext(now: Date(timeIntervalSince1970: 1_763_510_400), timeZone: .gmt) }
    /// Monday 16 November 2026, noon UTC.
    static let now = Date(timeIntervalSince1970: 1_794_830_400)
    /// A UTC calendar.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    /// `text` read with the caret at its end.
    static func read(_ text: String) -> SearchTextReading {
        reader.read(text, caret: (text as NSString).length)
    }

    /// A conversation `name`.
    static func conversation(_ name: String, membership: SearchMembership = .joined) -> SearchConversation {
        SearchConversation(room: try! RoomId("!\(name.filter(\.isLetter)):example.org"), name: name, mark: .publicRoom, line: .members(4), membership: membership, encrypted: false)
    }

    /// The open conversation Design Review, with no address.
    static let open = SearchOpenConversation(SearchPanelConversation(conversation("Design review"), alias: nil))

    /// A person.
    static func person(_ local: String, _ name: String) -> SearchPerson {
        SearchPerson(user: try! UserId("@\(local):example.org"), name: name)
    }

    /// A preview.
    static let preview = SearchMessagePreview(
        event: try! EventId("$m1"), room: try! RoomId("!glass:example.org"), sender: SearchSender(user: nil, name: "Maya"), context: .room(name: "glass", mark: .publicRoom),
        time: "8:40 AM", body: "Trying clear glass", marks: ["glass"])

    /// The content for `text` and `inputs`.
    static func content(_ text: String, _ inputs: SearchPanelInputs) -> SearchPanelContent {
        var inputs = inputs
        inputs.now = now
        inputs.calendar = calendar
        return SearchPanelRules.content(reading: read(text), inputs: inputs) { offer in
            switch offer {
            case .me: "Me"
            case .person(let person): person.name
            case .conversation(let conversation): conversation.conversation.name
            case .date(.today): "Today"
            case .date(.yesterday): "Yesterday"
            case .date(.lastSevenDays): "Last 7 Days"
            case .date(.lastThirtyDays): "Last 30 Days"
            case .date(.month(_, let month)): ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][month - 1]
            case .date(.typed(let text)): text
            case .fixed(let value): value.rawValue.capitalized
            }
        }
    }

    /// The action of the row at `index` for `text`.
    static func action(_ text: String, _ content: SearchPanelContent, row index: Int) -> SearchPanelAction {
        SearchPanelRules.action(of: content.rows[index], reading: read(text), now: now, calendar: calendar)
    }

    /// S2: the focused, empty panel lists the quick filters (In This Conversation only while one is open), at most five
    /// recent searches newest first, then the recent conversations, with the footer. Fails if In This Conversation shows
    /// with nothing open, if a sixth recent search is listed, or if the sections change order.
    @Test func searchSuggestionsShowQuickFiltersRecentSearchesAndRecents() {
        // Arrange
        var inputs = SearchPanelInputs(open: Self.open)
        inputs.recentSearches = ["six", "five", "four", "three", "two", "one"]
        inputs.recentConversations = [Self.conversation("glass"), Self.conversation("left", membership: .other)]

        // Act
        let opened = Self.content("", inputs)
        let closed = Self.content("  ", SearchPanelInputs())

        // Assert
        #expect(opened.chips == [.inConversation, .fromMe, .mentionsMe, .hasLink, .inThread, .more])
        #expect(opened.sections.map(\.header) == [.recentSearches, .recentConversations])
        #expect(opened.rows == [.recentSearch("six"), .recentSearch("five"), .recentSearch("four"), .recentSearch("three"), .recentSearch("two"), .recentConversation(Self.conversation("glass"))])
        #expect(opened.footer)
        #expect(closed.chips == [.fromMe, .mentionsMe, .hasLink, .inThread, .more])
        #expect(closed.sections.isEmpty)
    }

    /// Q17: each quick filter writes its clause after what is typed, a space and the caret after it; More shows the
    /// filter list. Fails if a chip replaces the text, writes another clause, or leaves the caret before the space.
    @Test func quickFilterWritesItsClause() {
        // Arrange
        let reading = Self.read("budget")
        let chips: [SearchQuickFilter] = [.inConversation, .fromMe, .mentionsMe, .hasLink, .inThread, .more]

        // Act
        let actions = chips.map { SearchPanelRules.action(of: $0, reading: reading, open: Self.open) }

        // Assert
        #expect(
            actions == [
                .write(SearchFieldEdit(text: "budget in:\"Design review\" ", caret: 26)), .write(SearchFieldEdit(text: "budget from:me ", caret: 15)),
                .write(SearchFieldEdit(text: "budget mentions:me ", caret: 19)), .write(SearchFieldEdit(text: "budget has:link ", caret: 16)),
                .write(SearchFieldEdit(text: "budget is:thread ", caret: 17)), .showFilterList,
            ])
    }

    /// S3: typing keeps the quick filters under the field (the lead's decision, Slack's `search/008`) and lists the
    /// address first, the query row, "Search in" the open conversation (absent once `in:` is written), then Filters,
    /// Conversations (five), People (three), Messages (three). Fails if the chips go while typing, a section moves, a
    /// limit is exceeded, or "Search in" shows beside an `in:` clause.
    @Test func typingListsRowsInTheSpecsOrder() {
        // Arrange
        var inputs = SearchPanelInputs(open: Self.open)
        inputs.conversations = (1...7).map { SearchPanelConversation(Self.conversation("glass \($0)"), alias: nil) }
        inputs.people = (1...5).map { Self.person("p\($0)", "Glass \($0)") }
        inputs.namedPerson = Self.person("gla", "Glass Smith")
        inputs.messages = Array(repeating: Self.preview, count: 4)

        // Act
        let typed = Self.content("glass", inputs)
        let scoped = Self.content("in:#glass:example.org glass", inputs)
        let address = Self.content("#glass:example.org", inputs)

        // Assert
        #expect(typed.chips == [.inConversation, .fromMe, .mentionsMe, .hasLink, .inThread, .more])
        #expect(typed.sections.map(\.header) == [nil, .filters, .conversations, .people, .messages])
        #expect(typed.sections[0].rows == [.query("glass"), .queryIn("glass", Self.open)])
        #expect(typed.sections.map(\.rows.count) == [2, 1, 5, 3, 3])
        #expect(!scoped.rows.contains { if case .queryIn = $0 { true } else { false } })
        #expect(address.rows.first == .address(.openRoom(try! RoomAlias("#glass:example.org"))))
    }

    /// M17, the owner's report ("sometimes it would match if a letter is there"): one or two letters show the query row,
    /// conversations and people, and never messages or filters, whatever the feeds answered; three letters show them.
    /// Fails if the panel lists messages for one letter.
    @Test func oneLetterShowsNoMessageSuggestions() {
        // Arrange
        var inputs = SearchPanelInputs()
        inputs.messages = [Self.preview]
        inputs.namedPerson = Self.person("ava", "Ava")
        inputs.conversations = [SearchPanelConversation(Self.conversation("alpha"), alias: nil)]

        // Act
        let one = Self.content("a", inputs)
        let two = Self.content("ab", inputs)
        let three = Self.content("abc", inputs)

        // Assert
        #expect(one.sections.map(\.header) == [nil, .conversations])
        #expect(two.sections.map(\.header) == [nil, .conversations])
        #expect(three.sections.map(\.header) == [nil, .filters, .conversations, .messages])
    }

    /// S5: after a modifier's colon only its values show, filtered by what follows; choosing one writes the clause and a
    /// space in place of what was typed, the caret after it. Fails if the query rows show at a modifier, if Me is not
    /// first, or if the clause is appended rather than replaced.
    @Test func modifierValuesFollowTheColon() {
        // Arrange
        var inputs = SearchPanelInputs()
        inputs.valuePeople = [Self.person("maya", "Maya Patel")]

        // Act
        let from = Self.content("budget from:m", inputs)
        let chosen = Self.action("budget from:m", from, row: 1)
        let dates = Self.content("before:", SearchPanelInputs())
        let yes = Self.content("on:yes", SearchPanelInputs())
        let has = Self.content("-has:li", SearchPanelInputs())
        let hasChosen = Self.action("-has:li", has, row: 0)

        // Assert
        #expect(from.rows == [.value(.from, .me), .value(.from, .person(Self.person("maya", "Maya Patel")))])
        #expect(chosen == .write(SearchFieldEdit(text: "budget from:@maya:example.org ", caret: 30)))
        #expect(dates.rows.count == 8)
        #expect(dates.rows.prefix(4) == [.value(.before, .date(.today)), .value(.before, .date(.yesterday)), .value(.before, .date(.lastSevenDays)), .value(.before, .date(.lastThirtyDays))])
        #expect(dates.rows.dropFirst(4).first == .value(.before, .date(.month(year: 2026, month: 11))))
        #expect(yes.rows == [.value(.on, .date(.yesterday))])
        #expect(hasChosen == .write(SearchFieldEdit(text: "-has:link ", caret: 10)))
    }

    /// Q12, O2: the date values write what they mean: Last 7 Days as `after:` the day seven days back, a month on `on:` as
    /// `during:` that month. Fails if Last 7 Days writes the modifier typed or a day off by one.
    @Test func dateValuesWriteTheirClauses() {
        // Arrange
        let calendar = Self.calendar

        // Act
        let seven = SearchPanelRules.clause(of: .date(.lastSevenDays), after: .before, now: Self.now, calendar: calendar)
        let month = SearchPanelRules.clause(of: .date(.month(year: 2026, month: 9)), after: .on, now: Self.now, calendar: calendar)

        // Assert
        #expect(seven == "after:2026-11-09")
        #expect(month == "during:2026-09")
    }

    /// S7: a value that names nothing says so in one row, with the closest matches under it; a date that cannot be read
    /// says so; a date in digits is offered as typed. Fails if an unresolved filter shows nothing, or a readable date is
    /// called unreadable.
    @Test func unresolvedFilterSaysSoAndOffersMatches() {
        // Arrange
        var inputs = SearchPanelInputs()
        inputs.valuePeople = []

        // Act
        let person = Self.content("from:avva", inputs)
        let conversation = Self.content("in:desgn", inputs)
        let someday = Self.content("before:someday", inputs)
        let typed = Self.content("before:2026-10-02", inputs)

        // Assert
        #expect(person.sections.first?.notice == .noPerson("avva"))
        #expect(conversation.sections.first?.notice == .noConversation("desgn"))
        #expect(someday.sections.first?.notice == .unreadableDate("someday"))
        #expect(typed.rows == [.value(.before, .date(.typed("2026-10-02")))])
    }

    /// S8, S9, Q13: a modifier Fabric does not have, and a star with fewer than three letters, show one notice and
    /// nothing else. Fails if `to:` is offered as text rows, or `bu*` lists rows.
    @Test func missingModifierSaysWhatToUse() {
        // Arrange
        let inputs = SearchPanelInputs()

        // Act
        let notices = ["to:ava", "is:saved", "has:star", "creator:x", "bu*"].map { Self.content($0, inputs) }

        // Assert
        #expect(notices.map { $0.sections.first?.notice } == [.missing(.to), .missing(.isSaved), .missing(.hasStar), .missing(.creator), .prefixTooShort])
        #expect(notices.allSatisfy { $0.rows.isEmpty })
    }

    /// S6, Q16: two letters beginning a modifier name offer the modifier first; Tab or Return writes its name and colon in
    /// place of the letters. Fails if one letter offers a modifier, or the name is appended to the letters.
    @Test func startingAModifierNameOffersIt() {
        // Arrange
        let inputs = SearchPanelInputs()

        // Act
        let two = Self.content("budget fr", inputs)
        let one = Self.content("f", inputs)
        let written = Self.action("budget fr", two, row: 0)

        // Assert
        #expect(two.rows.first == .modifier(.from))
        #expect(two.rows.first.map(SearchPanelRules.completes) == true)
        #expect(!one.rows.contains { if case .modifier = $0 { true } else { false } })
        #expect(written == .write(SearchFieldEdit(text: "budget from:", caret: 12)))
    }

    /// S3 row 3: a term naming a person becomes `from:` that person in place of the term. Fails if the clause is added
    /// after the term instead of replacing it.
    @Test func termNamingAPersonOffersTheFromFilter() throws {
        // Arrange
        var inputs = SearchPanelInputs()
        inputs.namedPerson = Self.person("ava", "Ava Chen")
        let content = Self.content("budget ava", inputs)
        let index = try #require(content.rows.firstIndex(of: .filter(.from(Self.person("ava", "Ava Chen")))))

        // Act
        let action = Self.action("budget ava", content, row: index)

        // Assert
        #expect(action == .write(SearchFieldEdit(text: "budget from:@ava:example.org ", caret: 29)))
    }

    /// R12: a name beginning with the query before one whose later word begins with it, before the rest; then by use
    /// (Slack's frecency); then alphabetically. Fails if use outranks the name's beginning, or ties are not alphabetical.
    @Test func namesOrderByBeginningThenUseThenAlphabet() {
        // Arrange
        let names = ["Zed design", "design review", "design ops", "Other", "designers"]
        let recent = Self.now.addingTimeInterval(-3600)

        // Act
        let ordered = SearchNameOrder.ordered(names, query: "des", name: { $0 }, use: { $0 == "designers" || $0 == "Zed design" ? [recent, recent] : [] }, now: Self.now)

        // Assert
        #expect(ordered == ["designers", "design ops", "design review", "Zed design", "Other"])
        #expect(SearchNameOrder.frecency([recent], now: Self.now) == 100)
        #expect(SearchNameOrder.frecency([Self.now.addingTimeInterval(-100 * 86400)], now: Self.now) == 0)
    }

    /// O6, V4: recent searches keep five, newest first, a search run again moves up, one can be removed and Clear removes
    /// all. Fails if a sixth is kept, a repeat is listed twice, or Clear leaves one.
    @Test func recentSearchesKeepFiveAndClear() async {
        // Arrange
        let recents = InMemoryRecentSearches()

        // Act
        for query in ["one", "two", "three", "four", "five", "six", "three", " "] {
            await recents.remember(query)
        }
        let kept = await recents.recent()
        await recents.forget("five")
        let afterForget = await recents.recent()
        await recents.forgetAll()
        let afterClear = await recents.recent()

        // Assert
        #expect(kept == ["three", "six", "five", "four", "two"])
        #expect(afterForget == ["three", "six", "four", "two"])
        #expect(afterClear.isEmpty)
    }

    /// The query language's reader: the caret's clause, a quoted value with its spaces read up to the caret, an excluded
    /// modifier, and the terms outside filters. Fails if a quoted name splits at its space or `-` is taken as part of the
    /// modifier's name.
    @Test func readerFindsTheClauseAtTheCaret() {
        // Arrange
        let text = "budget in:\"Design review\" -from:ben roadm"

        // Act
        let atEnd = Self.read(text)
        let inQuote = Self.reader.read(text, caret: 20)
        let excluded = Self.reader.read(text, caret: 35)

        // Assert
        #expect(atEnd.place == .words)
        #expect(atEnd.terms == ["budget", "roadm"])
        #expect(atEnd.lastTerm?.text == "roadm")
        #expect(atEnd.hasConversationFilter)
        #expect(inQuote.place == .modifierValue(.in, value: "Design re", range: 7..<25))
        #expect(excluded.place == .modifierValue(.from, value: "ben", range: 26..<35))
    }

    /// The query language's reader reads as the results page runs the text (part F's parser): a modifier Fabric does not
    /// have, a prefix too short, a modifier's name begun, a phrase and a prefix as terms, an excluded word left out, and
    /// `in:` as the conversation filter. Fails if the panel reads a clause otherwise than the parser the page runs.
    @Test func theQueryLanguagesReaderReadsAsThePageRuns() {
        // Arrange
        let texts = ["to:ben", "bu*", "budget fro", "\"design review\" -old budg* in:general"]

        // Act
        let readings = texts.map(Self.read)

        // Assert
        #expect(readings[0].place == .missing(.to))
        #expect(readings[1].place == .prefixTooShort)
        #expect(readings[2].place == .modifierName([.from], range: 7..<10))
        #expect(readings[2].lastTerm?.text == "fro")
        #expect(readings[3].terms == ["design review", "budg"])
        #expect(readings[3].hasConversationFilter)
        #expect(!readings[0].hasConversationFilter)
    }
}

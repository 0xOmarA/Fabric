import FabricCore
import FabricPresentation
import FabricSearch
import Foundation
import Testing

/// What the panel lists and what choosing a row or chip writes to the field.
@MainActor
struct SearchPanelRulesTests {
    static let dates = QueryDateContext(now: Date(timeIntervalSince1970: 1_763_510_400), timeZone: .gmt)
    /// Monday 16 November 2026, noon UTC.
    static let now = Date(timeIntervalSince1970: 1_794_830_400)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    /// `text` read with the caret at its end.
    static func read(_ text: String) -> SearchTextReading {
        SearchTextReading(text: text, caret: text.utf16.count, dates: dates)
    }

    static func conversation(_ name: String, membership: SearchMembership = .joined) -> SearchConversation {
        SearchConversation(room: try! RoomId("!\(name.filter(\.isLetter)):example.org"), name: name, mark: .publicRoom, line: .members(4), membership: membership, encrypted: false)
    }

    /// The open conversation Design Review, with no address.
    static let open = SearchOpenConversation(SearchPanelConversation(conversation("Design review"), alias: nil))

    static func person(_ local: String, _ name: String) -> SearchPerson {
        SearchPerson(user: try! UserId("@\(local):example.org"), name: name)
    }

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

    static func action(_ text: String, _ content: SearchPanelContent, row index: Int) -> SearchPanelAction {
        SearchPanelRules.action(of: content.rows[index], reading: read(text), now: now, calendar: calendar)
    }

    @Test func aRoomCalledDraftsStillOpensFirstAndTheSearchIsAvailable() {
        let room = Self.conversation("Drafts")
        var inputs = SearchPanelInputs()
        inputs.conversations = [SearchPanelConversation(room, alias: nil)]
        inputs.recentSearches = ["Drafts", "Drafts for review"]
        inputs.matchingPage = .drafts
        let search = Self.content("Drafts", inputs)
        #expect(search.rows.first == .query("Drafts") && !search.rows.contains(.page(.drafts)))
        inputs.leadsWithConversation = true
        let jump = Self.content("Drafts", inputs)
        #expect(jump.rows.last == .recentSearch("Drafts for review") && !jump.rows.contains(.recentSearch("Drafts")))
        #expect(Self.action("Drafts", jump, row: 0) == .openConversation(room))
        #expect(Self.action("Drafts", jump, row: 1) == .openPage(.drafts))
        #expect(Self.action("Drafts", jump, row: 2) == .run("Drafts"))
    }

    /// The focused, empty panel offers the newest ten recent queries and the recent conversations.
    @Test func focusedEmptyPanelShowsRecentSearchesAndConversations() {
        var inputs = SearchPanelInputs(open: Self.open)
        inputs.recentSearches = (1...11).reversed().map { "query \($0)" }
        inputs.recentConversations = [Self.conversation("glass"), Self.conversation("left", membership: .other)]

        let opened = Self.content("", inputs)
        let closed = Self.content("  ", SearchPanelInputs())

        #expect(opened.chips.isEmpty)
        #expect(opened.sections.map(\.header) == [.recentSearches, .recentConversations])
        #expect(opened.rows == (2...11).reversed().map { .recentSearch("query \($0)") } + [.recentConversation(Self.conversation("glass"))])
        #expect(opened.footer)
        #expect(closed.chips.isEmpty)
        #expect(closed.sections.isEmpty)
    }

    @Test func theSwitcherStartsWithWhereIWasWhileSearchKeepsMyPastQueriesFirst() {
        var inputs = SearchPanelInputs(open: Self.open)
        let previous = Self.conversation("museum")
        inputs.recentSearches = ["late train"]
        inputs.recentConversations = [Self.open.conversation.conversation, previous, Self.conversation("former", membership: .other)]
        let search = Self.content("", inputs)
        inputs.leadsWithConversation = true
        let jump = Self.content("", inputs)
        #expect(search.rows.first == .recentSearch("late train"))
        #expect(jump.rows == [.recentConversation(previous), .recentSearch("late train")])
        #expect(Self.action("", jump, row: 0) == .openConversation(previous))
    }

    /// Typing lists the query, matching conversations, people and recent searches in stable order.
    /// In Jump to Conversation, Down steps through every visible room before reaching a search.
    @Test func typingListsRowsInStableOrder() {
        var inputs = SearchPanelInputs(open: Self.open)
        inputs.conversations = (1...7).map { SearchPanelConversation(Self.conversation("glass \($0)"), alias: nil) }
        inputs.people = (1...5).map { Self.person("p\($0)", "Glass \($0)") }
        inputs.recentSearches = ["glass prototype", "sticker pack"]

        let typed = Self.content("glass", inputs)
        let scoped = Self.content("in:#glass:example.org glass", inputs)
        let address = Self.content("#glass:example.org", inputs)
        inputs.leadsWithConversation = true
        let jumping = Self.content("glass", inputs)

        #expect(typed.chips.isEmpty)
        #expect(typed.sections.map(\.header) == [nil, .conversations, .people, .recentSearches])
        #expect(typed.sections[0].rows == [.query("glass"), .queryIn("glass", Self.open)])
        #expect(typed.sections.map(\.rows.count) == [2, 5, 3, 1])
        #expect(jumping.sections.map(\.header) == [nil, .people, .recentSearches])
        #expect(jumping.sections[0].rows == typed.sections[1].rows + typed.sections[0].rows)
        #expect(scoped.rows == [.query("in:#glass:example.org glass")])
        let find = Self.open.clause + " glass"
        let action = Self.content(find, inputs)
        #expect(action.rows == [.queryIn("glass", Self.open)])
        #expect(Self.action(find, action, row: 0) == .run(find))
        let compound = Self.open.clause + " glass OR pine"
        #expect(Self.content(compound, inputs).rows == [.query(compound)])
        let previous = Self.open.clause + " Glass proof"
        inputs.recentSearches = [find, previous.lowercased(), previous, "glass proof"]
        let matching = Self.content(find, inputs)
        #expect(matching.rows == [.queryIn("glass", Self.open), .recentSearch(previous)])
        #expect(Self.action(find, matching, row: 1) == .run(previous))
        #expect(!scoped.footer)
        #expect(address.rows.first == .address(.openRoom(try! RoomAlias("#glass:example.org"))))
    }

    @Test func aLaterWordStillFindsTheRoomFirstWithoutDisplacingAnExplicitAddress() {
        var inputs = SearchPanelInputs(open: Self.open)
        inputs.leadsWithConversation = true
        inputs.conversations = [SearchPanelConversation(Self.conversation("team design"), alias: nil)]

        let typed = Self.content("design", inputs)

        #expect(typed.rows.first == .conversation(Self.conversation("team design"), query: "design"))
        #expect(Self.content("#design:example.org", inputs).rows.first == .address(.openRoom(try! RoomAlias("#design:example.org"))))
    }

    /// S5: after a modifier's colon only its values show, filtered by what follows; choosing one writes the clause and a
    /// space in place of what was typed, the caret after it. Fails if the query rows show at a modifier, if Me is not
    /// first, or if the clause is appended rather than replaced.
    @Test func modifierValuesFollowTheColon() {
        var inputs = SearchPanelInputs()
        inputs.valuePeople = [Self.person("maya", "Maya Patel")]

        let from = Self.content("budget from:m", inputs)
        let chosen = Self.action("budget from:m", from, row: 1)
        let dates = Self.content("before:", SearchPanelInputs())
        let yes = Self.content("on:yes", SearchPanelInputs())
        let has = Self.content("-has:li", SearchPanelInputs())

        #expect(from.rows == [.value(.from, .me), .value(.from, .person(Self.person("maya", "Maya Patel")))])
        #expect(chosen == .write(SearchFieldEdit(text: "budget from:@maya:example.org ", caret: 30)))
        #expect(dates.rows == [.query("before:")])
        #expect(yes.rows.isEmpty && yes.sections.first?.notice == .unreadableDate("yes"))
        #expect(has.rows == [.query("-has:li")])
    }

    /// Q12, O2: the date values write what they mean: Last 7 Days as `after:` the day seven days back, a month on `on:` as
    /// `during:` that month. Fails if Last 7 Days writes the modifier typed or a day off by one.
    @Test func dateValuesWriteTheirClauses() {
        let calendar = Self.calendar

        let seven = SearchPanelRules.clause(of: .date(.lastSevenDays), after: .before, now: Self.now, calendar: calendar)
        let month = SearchPanelRules.clause(of: .date(.month(year: 2026, month: 9)), after: .on, now: Self.now, calendar: calendar)

        #expect(seven == "after:2026-11-09")
        #expect(month == "during:2026-09")
    }

    /// Unreadable filter values show a notice. Calendar-checked date syntax stays searchable.
    @Test func unresolvedFilterSaysSoAndOffersMatches() {
        var inputs = SearchPanelInputs()
        inputs.valuePeople = []

        let person = Self.content("from:avva", inputs)
        let conversation = Self.content("in:desgn", inputs)
        let someday = Self.content("before:someday", inputs)
        let impossible = Self.content("on:2026-02-29", inputs)
        let typed = Self.content("on:2028-02-29", inputs)

        #expect(person.sections.first?.notice == .noPerson("avva"))
        #expect(conversation.sections.first?.notice == .noConversation("desgn"))
        #expect(someday.rows.isEmpty && someday.sections.first?.notice == .unreadableDate("someday"))
        #expect(impossible.rows.isEmpty && impossible.sections.first?.notice == .unreadableDate("2026-02-29"))
        #expect(typed.rows == [.query("on:2028-02-29")] && typed.sections.first?.notice == nil)
    }

    /// S8, S9, Q13: a modifier Fabric does not have, and a star with fewer than three letters, show one notice and
    /// nothing else. Fails if `to:` is offered as text rows, or `bu*` lists rows.
    @Test func missingModifierSaysWhatToUse() {
        let inputs = SearchPanelInputs()

        let notices = ["to:ava", "is:saved", "has:star", "creator:x", "bu*"].map { Self.content($0, inputs) }

        #expect(notices.map { $0.sections.first?.notice } == [.missing(.to), .missing(.isSaved), .missing(.hasStar), .missing(.creator), .prefixTooShort])
        #expect(notices.allSatisfy { $0.rows.isEmpty })
    }

    /// A filter name can also be an ordinary word. Return searches what was typed.
    /// Completing the offered filter still replaces just the last word.
    @Test func startingAModifierNameOffersIt() {
        let inputs = SearchPanelInputs()

        let two = Self.content("budget fr", inputs)
        let one = Self.content("f", inputs)
        let written = Self.action("budget fr", two, row: 1)

        #expect(two.rows == [.query("budget fr"), .modifier(.from)])
        #expect(Self.content("arrive in", inputs).rows.first == .query("arrive in"))
        let scoped = Self.open.clause + " let me"
        var supportsMentions = SearchPanelInputs(open: Self.open)
        supportsMentions.supportsMentions = true
        let find = Self.content(scoped, supportsMentions)
        #expect(Self.action(scoped, find, row: 0) == .run(scoped))
        #expect(find.rows.contains(.modifier(.mentions)))
        #expect(!one.rows.contains { if case .modifier = $0 { true } else { false } })
        #expect(written == .write(SearchFieldEdit(text: "budget from:", caret: 12)))
    }

    @Test func namesOrderByBeginningThenAlphabet() {
        let names = ["Zed design", "design review", "design ops", "Other", "designers"]
        let ordered = SearchNameOrder.ordered(names, query: "des", name: { $0 })
        #expect(ordered == ["design ops", "design review", "designers", "Zed design", "Other"])
    }

    /// O6, V4: recent searches keep ten, newest first, a search run again moves up, one can be removed and Clear removes
    /// all. Fails if an eleventh is kept, a repeat is listed twice, or Clear leaves one.
    @Test func recentSearchesKeepTenAndClear() async {
        let recents = InMemoryRecentSearches()

        for query in (1...12).map({ "query \($0)" }) + ["query 4", " "] {
            await recents.remember(query)
        }
        let kept = await recents.recent()
        await recents.forget("query 5")
        let afterForget = await recents.recent()
        await recents.forgetAll()
        let afterClear = await recents.recent()

        #expect(kept == ["query 4"] + (3...12).reversed().filter { $0 != 4 }.map { "query \($0)" })
        #expect(afterForget == kept.filter { $0 != "query 5" })
        #expect(afterClear.isEmpty)
    }

    /// The query language's reader: the caret's clause, a quoted value with its spaces read up to the caret, an excluded
    /// modifier, and the terms outside filters. Fails if a quoted name splits at its space or `-` is taken as part of the
    /// modifier's name.
    @Test func readerFindsTheClauseAtTheCaret() {
        let text = "budget in:\"Design review\" -from:ben roadm"

        let atEnd = Self.read(text)
        let inQuote = SearchTextReading(text: text, caret: 20, dates: Self.dates)
        let excluded = SearchTextReading(text: text, caret: 35, dates: Self.dates)

        #expect(atEnd.place == .words)
        #expect(atEnd.terms == ["budget", "roadm"])
        #expect(atEnd.lastTermRange == (text.utf16.count - 5)..<text.utf16.count)
        #expect(atEnd.hasConversationFilter)
        #expect(inQuote.place == .modifierValue(.in, value: "Design re", range: 7..<25))
        #expect(excluded.place == .modifierValue(.from, value: "ben", range: 26..<35))
    }

    /// The query language's reader reads as the results page runs the text (part F's parser): a modifier Fabric does not
    /// have, a prefix too short, a modifier's name begun, a phrase and a prefix as terms, an excluded word left out, and
    /// `in:` as the conversation filter. Fails if the panel reads a clause otherwise than the parser the page runs.
    @Test func theQueryLanguagesReaderReadsAsThePageRuns() {
        let texts = ["to:ben", "bu*", "budget fro", "\"design review\" -old budg* in:general"]

        let readings = texts.map(Self.read)

        #expect(readings[0].place == .missing(.to))
        #expect(readings[1].place == .prefixTooShort)
        #expect(readings[2].place == .modifierName([.from], range: 7..<10))
        #expect(readings[2].lastTermRange == 7..<10)
        #expect(readings[3].terms == ["design review", "budg"])
        #expect(readings[3].hasConversationFilter)
        #expect(!readings[0].hasConversationFilter)
    }
}

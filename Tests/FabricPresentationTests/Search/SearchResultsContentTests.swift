import FabricCore
import FabricPresentation
@testable import FabricSearch
import Testing

/// What the results card lists and what the suggestions panel offers (DESIGN.md 3.6.2 to 3.6.4), built from plain
/// inputs: the tabs and their counts, the joined-and-invited rule, the coverage note, the server row's table and the
/// typed rows' order.
@MainActor
struct SearchResultsContentTests {
    /// The query's room.
    static let room = try! RoomId("!glass:example.org")

    /// A message hit of `event` saying `text`, emphasising `emphasis`.
    static func hit(_ event: String, _ text: String, kind: SearchHitKind = .message, emphasis: SearchEmphasis = .queryTerms) -> SearchHit {
        SearchHit(event: try! EventId(event), room: room, key: SearchDocKey(rawValue: 1 << 20), text: UserText(text), kind: kind, emphasis: emphasis)
    }

    /// A card of `hit` in the room, found by the server alone when `onServer`.
    static func card(_ hit: SearchHit, onServer: Bool = false) -> SearchMessageCard {
        SearchMessageCard(
            hit: hit, context: .room(name: "glass-experiments", mark: .publicRoom), sender: SearchSender(user: nil, name: "Ben Ortiz"), time: "9:52 AM",
            onServer: onServer, marks: SearchMessageCard.marks(of: hit, query: "glass"))
    }

    /// A conversation `name` with `membership`.
    static func conversation(_ name: String, _ membership: SearchMembership) -> SearchConversation {
        SearchConversation(
            room: try! RoomId("!\(name):example.org"), name: name, mark: .publicRoom, line: .members(4), membership: membership, encrypted: false)
    }

    /// The content of `phase` with `conversations`, as a full account on example.org, online.
    static func content(
        _ phase: SearchPhase, conversations: [SearchConversation] = [], encrypted: Bool = false, indexing: Int = 0, online: Bool = true,
        server: SearchServerReach = .full(server: "example.org")
    ) -> SearchResultsContent {
        SearchResultsContent(
            SearchResultsInput(
                query: "glass", phase: phase, conversations: conversations, files: [], encryptedInScope: encrypted, indexing: indexing, online: online,
                server: server))
    }

    /// Conversations the account is in or invited to are listed and counted; one it knocked on, left or never joined
    /// is not (Browse Public Rooms finds those).
    @Test func conversationResultsListOnlyJoinedAndInvited() {
        // Arrange
        let found = [Self.conversation("joined", .joined), Self.conversation("invited", .invited), Self.conversation("other", .other)]

        // Act
        let content = Self.content(.listed([], .notOffered), conversations: found)
        let listed = content.items(for: .conversations).compactMap { if case .conversation(let row) = $0 { row.name } else { nil } }

        // Assert
        #expect(listed == ["joined", "invited"])
        #expect(content.counts[.conversations] == 2)
        #expect(content.counts[.all] == 2)
    }

    /// The note is the first row of every tab and says only what holds: the encrypted sentence when the scope holds an
    /// encrypted conversation, the indexing count in either form, the offline sentence; with nothing to say there is no
    /// note.
    @Test func coverageNoteFollowsScopeAndIndexing() {
        // Arrange
        let phase = SearchPhase.listed([Self.card(Self.hit("$a", "glass"))], .notOffered)

        // Act
        let quiet = Self.content(phase).coverageNote
        let encrypted = Self.content(phase, encrypted: true, indexing: 2)
        let plainIndexing = Self.content(phase, indexing: 1).coverageNote
        let offline = Self.content(phase, online: false).coverageNote
        let firsts = SearchTab.allCases.map { encrypted.items(for: $0).first }

        // Assert
        #expect(quiet == nil)
        #expect(encrypted.coverageNote == SearchCoverageNote(encryptedHere: true, indexing: 2, offline: false))
        #expect(firsts.allSatisfy { $0 == .coverageNote(SearchCoverageNote(encryptedHere: true, indexing: 2, offline: false)) })
        #expect(plainIndexing == SearchCoverageNote(encryptedHere: false, indexing: 1, offline: false))
        #expect(offline == SearchCoverageNote(encryptedHere: false, indexing: 0, offline: true))
    }

    /// The server row follows the model's progress (3.6.4's table): offered and more pages show the button, disabled
    /// offline; a page on its way the spinner; a failed page the failure; a finished search with nothing new the
    /// sentence; the footnote under each.
    @Test func serverSearchRowFollowsOfferedSearchingFailedFinished() {
        // Arrange
        let cards = [Self.card(Self.hit("$a", "glass"))]
        let footnote = SearchServerFootnote.searchesHistory(server: "example.org")

        // Act
        let offered = Self.content(.listed(cards, .offered)).server
        let more = Self.content(.listed(cards, .more)).server
        let offline = Self.content(.listed(cards, .offered), online: false).server
        let searching = Self.content(.listed(cards, .searching)).server
        let failed = Self.content(.listed(cards, .failed(.failed(.serverTransient)))).server
        let finishedEmpty = Self.content(.listed(cards, .finished)).server
        let finishedFound = Self.content(.listed([Self.card(Self.hit("$b", "glass"), onServer: true)], .finished)).server
        let messagesTab = Self.content(.listed(cards, .offered)).items(for: .messages).suffix(2)

        // Assert
        #expect(offered.row == .offered(enabled: true) && offered.footnote == footnote)
        #expect(more.row == .offered(enabled: true))
        #expect(offline.row == .offered(enabled: false))
        #expect(searching.row == .searching && searching.footnote == footnote)
        #expect(failed.row == .failed && failed.footnote == footnote)
        #expect(finishedEmpty.row == .noneFound)
        #expect(finishedFound.row == nil && finishedFound.footnote == footnote)
        #expect(Array(messagesTab) == [.serverRow(.offered(enabled: true)), .serverFootnote(footnote)])
    }

    /// A scope of encrypted conversations only is never offered a server search (the model's `.notOffered`): the list
    /// ends with its cards, no row and no footnote.
    @Test func encryptedOnlyScopeShowsNoServerSearchRow() {
        // Arrange
        let cards = [Self.card(Self.hit("$a", "glass"))]

        // Act
        let content = Self.content(.listed(cards, .notOffered), encrypted: true)
        let last = content.items(for: .all).last

        // Assert
        #expect(content.server.row == nil)
        #expect(content.server.footnote == nil)
        #expect(last == .message(cards[0]))
    }

    /// A guest has no server search (DC 9.10): whatever the progress, no row and no footnote.
    @Test func serverSearchRowAbsentForAGuest() {
        // Arrange
        let cards = [Self.card(Self.hit("$a", "glass"))]

        // Act
        let rows = [ServerSearchProgress.offered, .searching, .unsupported].map { Self.content(.listed(cards, $0), server: .guest).server }

        // Assert
        #expect(rows.allSatisfy { $0.row == nil && $0.footnote == nil })
    }

    /// A server that answered it does not search shows no row, and the footnote says so.
    @Test func unsupportedServerShowsTheFootnoteAlone() {
        // Arrange
        let phase = SearchPhase.listed([], .unsupported)

        // Act
        let server = Self.content(phase).server

        // Assert
        #expect(server.row == nil)
        #expect(server.footnote == .doesNotSearch(server: "example.org"))
    }

    /// The All tab lists the conversations (three at most, "Show All" when cut), then the message cards, then the
    /// server row; the tabs and their counts are the four of the card, with no other filter.
    @Test func messageResultsAreMessageCards() {
        // Arrange
        let cards = [Self.card(Self.hit("$a", "glass one")), Self.card(Self.hit("$b", "glass two"))]
        let found = (1...4).map { Self.conversation("room\($0)", .joined) }

        // Act
        let content = Self.content(.listed(cards, .notOffered), conversations: found)
        let all = content.items(for: .all)

        // Assert
        #expect(all.first == .groupHeader(.conversations, showAll: 4))
        #expect(all.filter { if case .conversation = $0 { true } else { false } }.count == 3)
        #expect(Array(all.suffix(3)) == [.groupHeader(.messages, showAll: nil), .message(cards[0]), .message(cards[1])])
        #expect(content.items(for: .messages) == cards.map(SearchListItem.message))
        #expect(content.counts == [.all: 6, .messages: 2, .conversations: 4, .files: 0])
    }

    /// A tab with nothing reads its own empty state, and the All tab "No Results"; loading shows the skeleton cards and
    /// a failure the unavailable state.
    @Test func emptyLoadingAndFailedTabsShowTheirStates() {
        // Arrange
        let tabs = SearchTab.allCases

        // Act
        let empty = Self.content(.listed([], .notOffered))
        let loading = Self.content(.loading).items(for: .all)
        let failed = Self.content(.failed).items(for: .messages)

        // Assert
        #expect(tabs.map { empty.items(for: $0) } == tabs.map { [.empty($0)] })
        #expect(loading == [.skeleton, .skeleton, .skeleton])
        #expect(failed == [.unavailable])
    }

    /// A server hit marks the words the server highlighted ("planning" for the query "plans"), a local hit the query's
    /// terms as typed (a phrase in its quotes, a repeated term once), which the marking parses as the search did, and
    /// marks only what matched: the beginning of "plans" and "Q3" for "plan q3", never the "plan" inside "explanation"
    /// (spec M9). Mistakes caught: the query split on spaces (a quoted phrase marked as two words with their quotes,
    /// A conversation the directory offered by its address shows the address that matched (DESIGN 3.6.2): "road" finds
    /// no word of "Q3 Planning" but the local part of `#roadmap:company.test`, so the row shows that address; "plan" finds
    /// the name, so no address shows; "company" begins only the server part, which never names a conversation, so none
    /// shows either. Mistakes caught: the address shown whatever the name shows, the server part taken as a match.
    @Test func aConversationOfferedByItsAddressShowsTheAddressThatMatched() throws {
        // Arrange
        let conversation = SearchConversation(
            room: try RoomId("!q3:company.test"), name: "Q3 Planning", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false,
            addresses: ["#roadmap:company.test", "#q3-plan:company.test"])

        // Act
        let byAddress = conversation.matchedAddress(for: "road")
        let byName = conversation.matchedAddress(for: "plan")
        let byServer = conversation.matchedAddress(for: "company")

        // Assert
        #expect(byAddress == "#roadmap:company.test")
        #expect(byName == nil)
        #expect(byServer == nil)
    }

    /// so never), the old marking of every substring.
    @Test func serverHitBoldsItsHighlights() {
        // Arrange
        let server = Self.hit("$s", "Q3 planning starts", emphasis: .serverHighlights([UserText("planning")]))
        let local = Self.hit("$l", "plans for Q3")

        // Act
        let serverMarks = SearchMessageCard.marks(of: server, query: "plans")
        let localMarks = SearchMessageCard.marks(of: local, query: "plans q3")
        let text = "an explanation of plans for Q3"
        let marked = SearchSuggestionRules.matchedRanges(in: text, query: SearchMessageCard.marks(of: local, query: "plan q3").joined(separator: " "))
            .map { String(text[$0]) }
        let phrase = SearchSuggestionRules.matchedRanges(in: "the plans for q3", query: SearchMessageCard.marks(of: local, query: "\"plans for\"").joined(separator: " "))
            .count

        // Assert
        #expect(serverMarks == ["planning"])
        #expect(localMarks == ["plans", "q3"])
        #expect(SearchMessageCard.marks(of: local, query: #"Plans "for Q3" plans"#) == ["Plans", #""for Q3""#])
        #expect(marked == ["plan", "Q3"])
        #expect(phrase == 1)
    }

    /// A query that parses as a room address offers to open it first, a user ID to message them first (unless the
    /// account may not), then the query row, then the joined and invited matches; a scoped search lists the query row
    /// alone.
    @Test func parsedAddressRowComesFirst() throws {
        // Arrange
        let matches = [Self.conversation("glass", .joined), Self.conversation("away", .other)]
        let rules = { (text: String, scoped: Bool, canMessage: Bool) in
            SearchSuggestionRules.content(
                text: text, scoped: scoped, recents: [], photos: [], photosExpanded: false, matches: matches, canMessage: { _ in canMessage })
        }

        // Act
        let room = rules("#design:example.org", false, true)
        let person = rules("@ava:example.org", false, true)
        let refused = rules("@ava:example.org", false, false)
        let plain = rules("glass", false, true)
        let scoped = rules("#design:example.org", true, true)

        // Assert
        #expect(room == .typing([.openAddress(try RoomAlias("#design:example.org")), .query("#design:example.org"), .conversation(matches[0])]))
        #expect(person == .typing([.messagePerson(try UserId("@ava:example.org")), .query("@ava:example.org"), .conversation(matches[0])]))
        #expect(refused == .typing([.query("@ava:example.org"), .conversation(matches[0])]))
        #expect(plain == .typing([.query("glass"), .conversation(matches[0])]))
        #expect(scoped == .typing([.query("#design:example.org")]))
    }

    /// Focused and empty, the panel lists up to six recent conversations and one row of six photos (24 once grown); with
    /// neither there is no panel; at most eight conversations follow the typed query.
    @Test func searchSuggestionsShowRecentsAndPhotos() throws {
        // Arrange
        let recents = (1...8).map { Self.conversation("recent\($0)", .joined) }
        let photos = try (1...30).map { SearchPhoto(event: try EventId("$p\($0)"), room: Self.room, sender: SearchSender(user: nil, name: ""), media: nil) }
        let rules = { (recents: [SearchConversation], photos: [SearchPhoto], expanded: Bool) in
            SearchSuggestionRules.content(
                text: "", scoped: false, recents: recents, photos: photos, photosExpanded: expanded, matches: recents, canMessage: { _ in true })
        }

        // Act
        let collapsed = rules(recents, photos, false)
        let grown = rules(recents, photos, true)
        let none = rules([], [], false)
        let typed = SearchSuggestionRules.content(
            text: "recent", scoped: false, recents: [], photos: [], photosExpanded: false, matches: recents, canMessage: { _ in true })

        // Assert
        #expect(collapsed == .recents(Array(recents.prefix(6)), photos: Array(photos.prefix(6)), photosExpanded: false))
        #expect(grown == .recents(Array(recents.prefix(6)), photos: Array(photos.prefix(24)), photosExpanded: true))
        #expect(none == .hidden)
        #expect(typed.selectableCount == 9)
    }
}

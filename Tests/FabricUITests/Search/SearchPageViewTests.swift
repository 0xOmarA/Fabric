import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSearch
import Foundation
import Observation
import Testing

@testable import FabricUI

/// The results page's views (DESIGN.md 3.6.8, the results page being built; spec S13 to S17, C4 to C10): the exact
/// words of every line, the marks a card draws, Show More, what VoiceOver reads, the first click, and the row writing
/// its clauses. Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchPageViewTests {
    /// The smallest results column keeps the whole picker inside the scroller and still reaches its last choice.
    @Test func aLongFacetFitsTheResultsViewportAndScrollsToItsLastRow() async throws {
        // Arrange
        let page = try Self.loadedPage()
        let results = try #require(page.view as? NSScrollView)
        results.frame.size = CGSize(width: 420, height: 260)
        await Self.shown(page)
        results.layoutSubtreeIfNeeded()
        let chip = try #require(page.chips.first { $0.role == .in })
        page.openFacet(.conversations, under: chip)
        let picker = try #require(page.popover)
        await page.model.settled()
        let values = (0..<10).map { index in
            SearchFacetValue(value: "#room-\(index):example.org", name: "Room \(index)", mark: .room(.publicRoom), recent: index < 2)
        }

        // Act
        picker.show(values, chosen: [])
        picker.layoutSubtreeIfNeeded()
        let last = try #require(picker.rows.last)
        let body = picker.choiceViewport
        let before = body.documentVisibleRect
        let document = try #require(body.documentView)
        body.contentView.scroll(to: CGPoint(x: 0, y: max(document.bounds.height - before.height, 0)))
        body.reflectScrolledClipView(body.contentView)

        // Assert
        #expect(results.documentVisibleRect.contains(picker.frame))
        #expect(!before.contains(last.frame))
        #expect(body.documentVisibleRect.contains(last.frame))
        #expect(!picker.field.frame.intersects(body.frame))
    }

    /// Equal display names have different stable visible and spoken addresses before either can be checked.
    @Test func equalFacetNamesShowDifferentTargets() throws {
        // Arrange
        let persons = try ["@juniper-1:example.org", "@juniper-2:example.org"].map { try UserId($0) }
        let people = persons.map { SearchFacetValue(value: $0.rawValue, name: "Juniper", mark: .person($0), recent: false) }
        let rooms = (1...2).map { index in
            SearchFacetValue(value: "!room-\(index):example.org", name: "#reading", mark: .room(.publicRoom),
                             recent: index == 1, address: "#reading-\(index):example.org")
        }
        let from = SearchFacetPopover(facet: .people, modifier: .from)
        let inside = SearchFacetPopover(facet: .conversations, modifier: .in)

        // Act
        from.show(people, chosen: [])
        inside.show(rooms, chosen: [rooms[1].value])
        let personAddresses = from.rows.compactMap(\.shownAddress)
        let roomAddresses = inside.rows.compactMap(\.shownAddress)
        let speaking = inside.rows.compactMap { $0.checkbox.accessibilityLabel() }
        let checked = inside.rows.filter { $0.checkbox.state == .on }.map(\.value.value)
        from.show(Array(people.prefix(1)), chosen: [])

        // Assert
        #expect(personAddresses == persons.map(\.rawValue))
        #expect(roomAddresses == rooms.compactMap(\.address))
        #expect(speaking == roomAddresses.map { "#reading, \($0)" })
        #expect(checked == [rooms[1].value] && from.rows.first?.shownAddress == nil)
    }

    /// Every wrap line and separator start on the reading side of the results column.
    @Test func theFilterStripMirrorsAllOfItsWrappedLines() async throws {
        // Arrange
        let page = try Self.loadedPage()
        page.view.frame.size = CGSize(width: 420, height: 340)
        await Self.shown(page)
        let placed: [NSView] = [page.categoryPicker] + page.chips
        page.document.userInterfaceLayoutDirection = .leftToRight
        page.refresh()
        let left = placed.map(\.frame)
        let gutter = page.divider.isHidden ? nil : page.divider.frame

        // Act
        page.document.userInterfaceLayoutDirection = .rightToLeft
        page.refresh()
        let right = placed.map(\.frame)
        let width = page.document.bounds.width

        // Assert
        #expect(Set(left.map(\.minY)).count > 1)
        #expect(left.count == right.count)
        for (one, other) in zip(left, right) {
            #expect(one.minY == other.minY && one.size == other.size)
            #expect(abs(one.minX + other.maxX - width) <= 1)
        }
        if let gutter {
            #expect(!page.divider.isHidden)
            #expect(abs(gutter.minX + page.divider.frame.maxX - width) <= 1)
        }
    }

    /// The title and the reused In chip share the current query's subscription, including after it is cleared.
    @Test func inChipAndTitleShareTheCurrentConversationPhoto() throws {
        // Arrange
        let gull = try SearchPersonPhotoTests.filterConversation("gull")
        let tern = try SearchPersonPhotoTests.filterConversation("tern")
        let gullURI = try #require(gull.photo)
        let ternURI = try #require(tern.photo)
        let cached = try RoomListAvatarTests.image()
        let late = try RoomListAvatarTests.image()
        let avatars = SearchPersonPhotoTests.LateAvatars()
        avatars.kept[gullURI] = cached
        let page = try Self.loadedPage(avatars: avatars)
        page.conversationName = { value in [gull, tern].first { $0.room.rawValue == value } }
        page.model.search("pricing in:\(gull.room.rawValue)")
        page.refresh()
        let chip = try #require(page.chips.first { $0.role == .in })
        let picture = try #require(SearchPersonPhotoTests.avatars(in: chip).first)
        let first = picture.content
        let cachedTitle = Self.attachmentPicture(page.titleLabel.attributedStringValue)

        // Act
        page.model.search("pricing in:\(tern.room.rawValue)")
        page.refresh()
        let second = picture.content
        let fallbackTitle = Self.attachmentPicture(page.titleLabel.attributedStringValue)
        avatars.waiting.first { $0.uri == gullURI }?.deliver(cached)
        let afterStale = picture.content
        avatars.waiting.first { $0.uri == ternURI }?.deliver(late)
        let received = picture.content
        let receivedTitle = Self.attachmentPicture(page.titleLabel.attributedStringValue)
        let reused = SearchPersonPhotoTests.avatars(in: chip).first === picture
        page.model.search("pricing")
        page.refresh()
        avatars.waiting.first { $0.uri == ternURI }?.deliver(late)

        // Assert
        #expect(avatars.waiting.map(\.uri) == [gullURI, ternURI])
        #expect(first == .photo(cached))
        #expect(second == .defaultAvatar(userID: try UserId("@tern:example.org")))
        #expect(afterStale == second)
        #expect(received == .photo(late))
        #expect(reused)
        #expect(cachedTitle != nil && receivedTitle == cachedTitle && fallbackTitle != cachedTitle)
        #expect(SearchPersonPhotoTests.avatars(in: chip).isEmpty)
        #expect(picture.content == .personNotKnown)
        #expect(Self.attachmentPicture(page.titleLabel.attributedStringValue) == nil)
    }

    /// Image bytes for the title's single conversation attachment.
    private static func attachmentPicture(_ title: NSAttributedString) -> Data? {
        guard let attributed = try? AttributedString(title, including: \.appKit) else {
            return nil
        }
        return attributed.runs.compactMap { $0.appKit.attachment?.image?.tiffRepresentation }.first
    }

    /// Mistake: a coverage sentence that differs from the table's words, a missing link, or the ranking bound left
    /// out. Every state's sentence, in the table's order.
    @Test func coverageNoteSaysEachStateInTheTablesWords() throws {
        // Arrange
        let calendar = Self.calendar
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let march = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 12)))
        let june = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 3)))
        let english = Locale(identifier: "en_US")
        let say = { (facts: SearchCoverageFacts) in
            SearchPageWords.coverage(facts, now: now, calendar: calendar, locale: english).map { Self.plain($0) }
        }

        // Act
        let complete = say(.complete)
        let downloading = say(SearchCoverageFacts(downloading: SearchShortHistory(oldest: march, conversations: 3)))
        let thisYear = say(SearchCoverageFacts(downloading: SearchShortHistory(oldest: june, conversations: 1)))
        let waiting = say(SearchCoverageFacts(waitingForKeys: SearchUnreadMessages(messages: 12, conversations: 2)))
        let never = say(SearchCoverageFacts(neverReadable: SearchUnreadMessages(messages: 40, conversations: 1)))
        let indexing = say(SearchCoverageFacts(indexingPercent: 62))
        let searching = say(SearchCoverageFacts(server: .searching(server: "example.org")))
        let failed = say(SearchCoverageFacts(server: .failed(server: "example.org")))
        let offline = say(SearchCoverageFacts(server: .offline(server: "example.org")))
        let unsupported = say(SearchCoverageFacts(server: .unsupported(server: "example.org", before: march, conversations: 2)))

        // Assert
        #expect(complete.isEmpty)
        #expect(downloading.map(\.text) == ["Searched back to March 2024 in 3 conversations. Older messages are still downloading."])
        #expect(downloading.map(\.link) == [.showConversations])
        #expect(thisYear.map(\.text) == ["Searched back to June 3 in 1 conversation. Older messages are still downloading."])
        #expect(waiting.map(\.text) == ["12 messages in 2 conversations can't be read yet, so they weren't searched."])
        #expect(waiting.map(\.link) == [.showConversations])
        #expect(never.map(\.text) == ["40 messages in 1 conversation can't be decrypted, so they weren't searched."])
        #expect(never.map(\.link) == [nil])
        #expect(indexing.map(\.text) == ["Still preparing search: 62% of messages are searchable so far."])
        #expect(searching.map(\.text) == ["Searching older messages on example.org…"])
        #expect(searching.map(\.spinner) == [true])
        #expect(failed.map(\.text) == ["Couldn't search older messages on example.org."])
        #expect(failed.map(\.link) == [.tryAgain])
        #expect(offline.map(\.text) == ["Older messages on example.org will be searched when you're back online."])
        #expect(unsupported.map(\.text) == ["example.org doesn't search older messages, so messages before March 2024 in 2 conversations weren't searched."])
    }

    /// Search carries the account's outage even after hiding the sidebar, while coverage stays truthful to the query.
    @Test func searchKeepsTheAccountStatusAndTheAvailableCoverage() throws {
        // Arrange
        let calendar = Self.calendar
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let english = Locale(identifier: "en_US")
        let connection = SearchAccountConnection(server: "example.org", summary: "Can't reach example.org · Fabric will keep trying")
        let preparing = SearchCoverageFacts(indexingPercent: 99, server: .searching(server: "example.org"))

        // Act
        let complete = SearchPageWords.coverage(.complete, now: now, calendar: calendar, locale: english, connection: connection).map(Self.plain)
        let offline = SearchPageWords.coverage(preparing, now: now, calendar: calendar, locale: english, connection: connection).map(Self.plain)
        let online = SearchPageWords.coverage(preparing, now: now, calendar: calendar, locale: english).map(Self.plain)

        // Assert
        #expect(complete.map(\.text) == [connection.summary])
        #expect(offline.map(\.text) == [
            "Older messages on example.org will be searched when you're back online.", "Still preparing search: 99% of messages are searchable so far.",
        ])
        #expect(offline.allSatisfy { !$0.spinner && $0.link == nil })
        #expect(online.last?.spinner == true)
    }

    /// Mistake: Show Conversations doing nothing (the owner's report 12 of 2026-11-22), a list without the reason or
    /// what the person can do, a conversation left out, or a chosen conversation not opened.
    @Test func showConversationsListsEveryIncompleteConversationAndOpensTheChosenOne() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)
        let march = try #require(Self.calendar.date(from: DateComponents(year: 2024, month: 3, day: 12)))
        let short = try RoomId("!short:example.org")
        let fresh = try RoomId("!fresh:example.org")
        let locked = try RoomId("!locked:example.org")
        page.model.coverage = SearchCoverageFacts(
            downloading: SearchShortHistory(oldest: march, conversations: 2), waitingForKeys: SearchUnreadMessages(messages: 12, conversations: 1),
            incomplete: [
                SearchIncompleteConversation(room: locked, name: "launch-plans", limit: .waitingForKeys(messages: 12)),
                SearchIncompleteConversation(room: short, name: "design-review", limit: .searchedBack(to: march)),
                SearchIncompleteConversation(room: fresh, name: "Ava Chen", limit: .notDownloaded),
            ])
        page.refresh()
        var popped: [NSMenu] = []
        page.popsMenu = { menu, _ in popped.append(menu) }
        var opened: [RoomId] = []
        page.openedConversation = { opened.append($0) }
        let link = try #require(page.note.links.first { $0.link.hasSuffix("show-conversations") })

        // Act
        page.note.follow(link.link)
        let menu = try #require(popped.first)
        let chosen = try #require(menu.items.first { $0.title == "launch-plans" })
        page.incompleteChosen(chosen)

        // Assert
        #expect(popped.count == 1)
        #expect(
            menu.items.map { $0.isSeparatorItem ? "—" : Self.plain($0.title) } == [
                "Still Downloading", "Older messages are searched as they arrive.", "design-review", "Ava Chen", "—",
                "Can't Be Read Yet", "Verify this Mac or enter your recovery key to read them.", "launch-plans",
            ])
        #expect(
            menu.items.compactMap { $0.subtitle.map(Self.plain) } == [
                "Searched back to March 2024", "History not downloaded", "12 messages can't be read yet",
            ])
        #expect(menu.items.filter(\.isEnabled).compactMap { $0.representedObject as? RoomId } == [short, fresh, locked])
        #expect(opened == [locked])
    }

    /// Mistake: the ranking bound left unsaid, said in the coverage note, or in other words (O9; the lead's decision of
    /// 2026-11-17: one quiet line at the end of the list).
    @Test func theRankingBoundIsOneQuietLineAfterTheResults() {
        // Arrange
        let english = Locale(identifier: "en_US")

        // Act
        let bounded = SearchPageWords.rankedLine(.newest(200_000), locale: english).map { Self.plain($0) }
        let every = SearchPageWords.rankedLine(.everyMatch, locale: english)

        // Assert
        #expect(bounded == "These are the best matches among the newest 200,000. To narrow your search, add another word or sort by Newest.")
        #expect(every == nil)
    }

    /// Mistake: several states joined in another order, or one sentence lost.
    @Test func severalCoverageStatesJoinInTheTablesOrder() throws {
        // Arrange
        let calendar = Self.calendar
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let march = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 12)))
        let facts = SearchCoverageFacts(
            downloading: SearchShortHistory(oldest: march, conversations: 3), waitingForKeys: SearchUnreadMessages(messages: 1, conversations: 1),
            server: .failed(server: "example.org"))

        // Act
        let sentences = SearchPageWords.coverage(facts, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
            .map { Self.plain($0) }

        // Assert
        #expect(sentences.map(\.text) == [
            "Searched back to March 2024 in 3 conversations. Older messages are still downloading.",
            "1 message in 1 conversation can't be read yet, so they weren't searched.",
            "Couldn't search older messages on example.org.",
        ])
        #expect(sentences.map(\.link) == [.showConversations, nil, .tryAgain])
    }

    /// Mistake: a count line that says a number while counting, drops the bound's "+", or ignores the locale's
    /// grouping (S16).
    @Test func countLineSaysOneManyTheBoundAndSearching() {
        // Arrange
        let english = Locale(identifier: "en_US")

        // Act
        let words = [nil, SearchCount.exact(1), .exact(248), .exact(12_480), .atLeast(1_000)].map { Self.plain(SearchPageWords.count($0, locale: english)) }
        let categories = [nil, SearchCount.exact(0), .atLeast(1_000)].map { SearchPageWords.categoryCount($0, locale: english) }

        // Assert
        #expect(words == ["Searching…", "1 result", "248 results", "12,480 results", "1,000+ results"])
        #expect(categories == ["…", "0", "1,000+"])
    }

    /// Mistake: a card marking where the query's words appear instead of the spans the source gave (S17: the engine
    /// says which form matched where). "pricing" appears twice; only the second span is given, so only it is marked.
    @Test func aCardMarksExactlyTheSpansGiven() throws {
        // Arrange
        let text = "pricing notes: the new pricing starts Monday"
        let given = SearchMatchSpan(23..<30, grade: .accented)

        // Act
        let excerpt = SearchCardExcerpt.make(text: text, matches: [given], edited: false, width: 600, whole: false)

        // Assert
        #expect(excerpt.marked == [NSRange(location: 23, length: 7)])
        #expect(!excerpt.cut)
        let drawn = try AttributedString(excerpt.text, including: \.appKit)
        let filled = drawn.runs.filter { $0.appKit.backgroundColor != nil }.map { NSRange($0.range, in: drawn) }
        #expect(filled == [NSRange(location: 23, length: 7)])
    }

    /// Mistake: a long message drawn whole, cut without Show More, cut away from its first match, or Show More not
    /// growing it to the whole message (S17).
    @Test func aLongMessageIsCutAroundItsMatchAndShowMoreShowsItAll() {
        // Arrange
        let filler = String(repeating: "The quarterly plan covers hiring, budgets and the office move in detail. ", count: 8)
        let text = filler + "The renewal pricing is final. " + filler
        let start = (filler as NSString).length + ("The renewal " as NSString).length
        let span = SearchMatchSpan(start..<(start + 7), grade: .accented)

        // Act
        let cut = SearchCardExcerpt.make(text: text, matches: [span], edited: false, width: 520, whole: false)
        let whole = SearchCardExcerpt.make(text: text, matches: [span], edited: false, width: 520, whole: true)

        // Assert
        #expect(cut.cut)
        #expect(cut.lines <= 3)
        #expect(cut.text.string.hasPrefix("… "))
        #expect(cut.text.string.contains("pricing"))
        #expect(cut.showMore.map { (cut.text.string as NSString).substring(with: $0) } == "Show More")
        #expect(cut.marked.count == 1)
        #expect(cut.marked.first.map { (cut.text.string as NSString).substring(with: $0) } == "pricing")
        #expect(!whole.cut)
        #expect(whole.text.string == text)
    }

    /// Mistake: chips VoiceOver cannot tell apart: a menu chip must read as a pop-up button naming its value
    /// ("From, Ava Chen"), a toggle as a checkbox with its state (3.6.6).
    @Test func chipsReadTheirRoleNameAndValue() async throws {
        // Arrange
        let from = SearchFilterChip(role: .from, symbol: .personFill, words: "From", chosen: false, spokenName: "From")
        let page = try Self.loadedPage()
        await Self.shown(page)
        let kind = try #require(page.categoryPicker.cell)
        let toggle = SearchFilterChip(role: .toggle(.hasLink), symbol: .link, words: "Has a Link", chosen: false, spokenName: "Has a Link")

        // Act
        from.show(words: "From Ava Chen", chosen: true)
        toggle.show(words: "Has a Link", chosen: true)

        // Assert
        #expect(from.accessibilityRole() == .popUpButton)
        #expect(from.accessibilityLabel() == "From")
        #expect(from.accessibilityValue() as? String == "From Ava Chen")
        #expect(toggle.accessibilityRole() == .checkBox)
        #expect(toggle.accessibilityLabel() == "Has a Link")
        #expect(toggle.accessibilityValue() as? Int == 1)
        #expect(kind.accessibilityRole() == .menuButton)
        #expect(kind.accessibilityLabel()?.isEmpty == false)
        #expect(kind.accessibilityValue() as? String == SearchPageWords.kind(.messages))
    }

    /// Mistake: a part of the page acting on the click that only brings Fabric forward from another app.
    @Test func noPartOfThePageTakesTheFirstClick() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)

        // Act
        let parts: [NSView] = [page.document, page.categoryPicker, page.sortButton, page.clearFilters, page.note, page.correction, page.correctionAction]
            + page.chips + page.cards

        // Assert
        #expect(!page.cards.isEmpty)
        for part in parts {
            #expect(!part.acceptsFirstMouse(for: nil), "\(type(of: part))")
        }
    }

    /// The filtered empty result measures the hint it actually shows and places its action 12 pt later.
    @Test func aFilterEmptyStateFitsTheHintAndClearAction() async throws {
        // Arrange
        let page = try Self.loadedPage()
        page.view.frame.size.width = 760

        // Act
        page.model.search("zyxwvutsrqponmlkjihgfedcba has:link")
        await Self.shown(page)
        page.document.needsLayout = true
        page.document.layoutSubtreeIfNeeded()

        // Assert
        #expect(!page.emptyHint.isHidden && !page.emptyButton.isHidden)
        #expect(page.emptyHint.frame.height > 0 && page.emptyHint.frame.height < 66)
        #expect(page.emptyButton.frame.minY - page.emptyHint.frame.maxY == 12)
    }

    /// The lead's rule of 2026-11-18 20:45. Mistake: a toggle or popover the engine answering cannot answer offered
    /// anyway, or the divider left where no popover chip stands before it; or a filter row on today's engine's page,
    /// which answers none.
    @Test func theRowOffersOnlyTheFiltersTheEngineHonours() async throws {
        // Arrange
        let some = SearchHonouredFilters(toggles: [.hasLink, .inThread], facets: [.people])
        let partial = try Self.loadedPage(filters: some)
        let none = try Self.loadedPage(filters: SearchHonouredFilters(toggles: [], facets: []))

        // Act
        await Self.until { if case .shown = partial.model.state { partial.model.filters == some } else { false } }
        partial.refresh()
        await Self.until { if case .shown = none.model.state { none.model.filters.facets.isEmpty } else { false } }
        none.refresh()

        // Assert
        #expect(partial.chips.map(\.role) == [.from, .toggle(.hasLink), .toggle(.inThread), .more])
        #expect(!partial.divider.isHidden)
        #expect(partial.divider.frame.minX > (partial.chips.first { $0.role == .from }?.frame.maxX ?? .infinity))
        #expect(none.chips.isEmpty)
        #expect(none.categoryPicker.itemArray.filter { !$0.isHidden }.count == SearchResultKind.allCases.count)
        #expect(none.divider.isHidden)
    }

    /// The real window's check (2026-11-19, today's engine: VoiceOver said only "Newest", and the switch's check found no
    /// control named "Sorted by"). Mistake: the sort control named by the order it shows when the engine honours one
    /// order and it is no menu; it is "Sorted by" with the order as its value, menu or not.
    @Test func theSortControlIsNamedSortedByWhateverItShows() async throws {
        // Arrange
        let one = try Self.loadedPage(sorts: [.newest])
        let every = try Self.loadedPage()

        // Act
        await Self.until { if case .shown = one.model.state { one.model.sorts == [.newest] } else { false } }
        one.refresh()
        await Self.shown(every)

        // Assert
        #expect(one.sortButton.cell?.accessibilityLabel() == "Sorted by")
        #expect(one.sortButton.cell?.accessibilityValue() as? String == "Newest")
        #expect(!one.sortButton.isEnabled)
        #expect(every.sortButton.cell?.accessibilityLabel() == "Sorted by")
        #expect(every.sortButton.cell?.accessibilityValue() as? String == "Most Relevant (default)")
    }

    /// DESIGN.md 3.6.8.6. Mistake: the count never announced, announced again for the same search shown again,
    /// not announced when a filter changes it, announced while VoiceOver does not run, or spoken above medium priority.
    @Test func theCountIsAnnouncedOncePerSearchWhileVoiceOverRuns() async throws {
        // Arrange
        let page = try Self.loadedPage()
        let poster = RecordingPoster()
        page.poster = poster
        page.screenReader = SwitchedScreenReader()
        let silent = try Self.loadedPage()
        let unheard = RecordingPoster()
        silent.poster = unheard
        silent.screenReader = SwitchedScreenReader(running: false)
        await Self.shown(page)
        await Self.shown(silent)
        let firstLine = page.countLine.stringValue

        // Act
        page.refresh()
        page.model.toggle(.hasLink)
        await Self.until { if case .shown(let shown) = page.model.state { shown.request.text == "pricing has:link" } else { false } }
        page.refresh()
        let secondLine = page.countLine.stringValue

        // Assert
        #expect(poster.announcements == [firstLine, secondLine])
        #expect(poster.priorities == [.medium, .medium])
        #expect(unheard.announcements.isEmpty)
    }

    /// DESIGN.md 3.6.8.3 item 5. Mistake: More's items written as clauses ("has:file") rather than words, Date, Has,
    /// With…, Mentions… or Direct Messages Only missing, Type offered outside Files, or With… opening a popover that
    /// writes `from:`.
    @Test func moreOffersTheDesignsFiltersInWords() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)

        // Act
        let titles = page.moreMenu().items.map(\.title)
        let dates = page.moreMenu().items.first?.submenu?.items.map(\.title)
        let has = page.moreMenu().items.dropFirst().first?.submenu?.items.map(\.title)
        page.model.choose(SearchResultKind.files)
        await Self.until { if case .shown(let shown) = page.model.state { shown.request.kind == .files } else { false } }
        page.refresh()
        let filesTitles = page.moreMenu().items.map(\.title)
        let with = try #require(page.moreMenu().items.first { $0.title == "With…" })
        page.peopleChosen(with)
        let written = page.popover?.modifier

        // Assert
        #expect(titles == ["Date", "Has", "With…", "Mentions…", "Direct Messages Only"])
        #expect(dates == ["Any Time", "Today", "Yesterday", "Last 30 Days", "This Year"])
        #expect(has == ["Link", "File", "Image", "Video", "Audio", "Poll", "Location", "Pinned", "Reaction"])
        #expect(filesTitles == ["Date", "Has", "With…", "Mentions…", "Type", "Direct Messages Only"])
        #expect(written == .with)
    }

    /// C-62: the Files kind lists each file as a file row (its 36 pt lead, its name and "sender · conversation · date")
    /// and reads each file's message from the store, so a row's lead shows the picture its conversation has. Mistake:
    /// the bare name labels, or no read of the files' messages, so no row could ever show a picture.
    @Test func filesAreFileRowsWhoseMessagesAreRead() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)
        let (asks, continuation) = AsyncStream.makeStream(of: [EventId].self)
        page.model.itemReader = AskedSearchItems(asks: continuation)
        let picture = try #require(try SearchFileLeadGalleryPicture.make())

        // Act
        page.model.choose(SearchResultKind.files)
        await Self.until { if case .shown(let shown) = page.model.state { shown.request.kind == .files } else { false } }
        page.refresh()
        continuation.finish()
        var asked: [EventId] = []
        for await events in asks {
            asked += events
        }
        let files: [SearchFileHit] =
            if case .shown(let shown) = page.model.state { shown.items.compactMap { if case .file(let hit) = $0 { hit } else { nil } } } else { [] }
        let first = try #require(page.fileRows.first)
        let glyphFirst = first.row.lead.showsPicture
        first.row.showPicture(picture)

        // Assert
        #expect(!files.isEmpty)
        #expect(page.rows.count == files.count && page.rows.allSatisfy { $0 is SearchPageFileCard })
        #expect(page.fileRows.map(\.event) == files.map(\.event))
        #expect(Set(files.map(\.event)).isSubset(of: Set(asked)))
        #expect(first.row.shared.stringValue.hasPrefix("\(files[0].sender.name) · \(files[0].roomName) · "))
        #expect(!glyphFirst && first.row.lead.showsPicture)
    }

    /// The real window's check (2026-11-19: Find Next changed nothing an assistive application could read). Mistake: the
    /// chosen result only drawn, never the selected cell VoiceOver reads, or the one chosen before left selected.
    @Test func theChosenResultIsTheSelectedCellForVoiceOver() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)

        // Act
        page.step(1)
        let first = page.cards.map { $0.isAccessibilitySelected() }
        page.step(1)
        let second = page.cards.map { $0.isAccessibilitySelected() }

        // Assert
        #expect(Array(first.prefix(2)) == [true, false])
        #expect(Array(second.prefix(2)) == [false, true])
        #expect(second.filter { $0 }.count == 1)
    }

    /// Mistake: a filter that changes the list without writing its clause, or a category in the menu lacking its count.
    @Test func theRowWritesItsClausesAndShowsCountsForEveryCategory() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)
        let toggle = try #require(page.chips.first { $0.role == .toggle(.hasLink) })

        // Act
        toggle.performClick(nil)
        await Self.until { if case .shown(let shown) = page.model.state { shown.request.text == "pricing has:link" } else { false } }
        page.refresh()
        let categories = page.categoryPicker.itemArray.filter { !$0.isHidden }.map { Self.plain($0.title) }

        // Assert
        #expect(page.model.text.text == "pricing has:link")
        #expect(page.chips.first { $0.role == .toggle(.hasLink) }?.chosen == true)
        #expect(!page.clearFilters.isHidden)
        #expect(categories.count == 4)
        #expect(categories.first?.hasPrefix("Messages ") == true)
        #expect(categories.last?.hasPrefix("People ") == true)
        #expect(categories.allSatisfy { $0.last?.isNumber == true })
    }

    /// Mistake: a native menu action retains two selections or leaves filters that People cannot use.
    @Test func choosingAKindFromTheMenuChecksOnlyThatKind() async throws {
        // Arrange
        let page = try Self.loadedPage(filters: .every)
        await Self.shown(page)
        let menu = try #require(page.categoryPicker.menu)
        let people = try #require(menu.items.first { Self.plain($0.title).hasPrefix("People ") })

        // Act
        menu.performActionForItem(at: menu.index(of: people))
        await Self.until { if case .shown(let shown) = page.model.state { shown.request.kind == .people } else { false } }
        page.refresh()

        // Assert
        #expect(page.model.kind == .people)
        #expect(page.categoryPicker.menu === menu)
        #expect(menu.items.filter { $0.state == .on } == [people])
        #expect(page.categoryPicker.cell?.accessibilityValue() as? String == SearchPageWords.kind(.people))
        #expect(page.chips.isEmpty)
        #expect(page.sortButton.isHidden)
        #expect(page.countLine.frame.minY == page.categoryPicker.frame.maxY + 10)
    }

    /// Mistake: a count that shares the sort line or a category chooser that uses a separate row even when filters fit.
    @Test func theWidePageStartsWithOneFilterRowThenStacksSortAndCount() async throws {
        // Arrange
        let page = try Self.loadedPage()

        // Act
        await Self.shown(page)

        // Assert
        let from = try #require(page.chips.first { $0.role == .from })
        #expect(page.categoryPicker.frame.minX == page.titleLabel.frame.minX)
        #expect(page.categoryPicker.frame.minY == from.frame.minY)
        #expect(page.categoryPicker.frame.maxX + 8 == from.frame.minX)
        #expect(page.countLine.frame.minX == page.titleLabel.frame.minX)
        #expect(page.countLine.frame.minY == page.sortButton.frame.maxY + 4)
    }

    /// Mistake: a bounded page that does not say so, or says it somewhere other than after its last result.
    @Test func aBoundedPageEndsWithTheRankedLine() async throws {
        // Arrange
        let page = try Self.loadedPage(ranked: .newest(200_000))

        // Act
        await Self.shown(page)
        page.view.layoutSubtreeIfNeeded()

        // Assert
        let last = try #require(page.cards.last)
        #expect(!page.rankedLine.isHidden)
        #expect(page.rankedLine.frame.minY >= last.frame.maxY)
        #expect(Self.plain(page.rankedLine.stringValue).hasPrefix("These are the best matches among the newest 200,000."))
    }

    /// Mistake: a hit from a conversation the person left looking like any other (the lead's decision of 2026-11-17).
    @Test func aHitFromALeftConversationSaysLeft() throws {
        // Arrange
        let calendar = Self.calendar
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let record = SearchPageRecord(
            event: try EventId("$left:example.org"), room: try RoomId("!old:example.org"), sender: try UserId("@sara:example.org"), threadRoot: nil,
            kinds: [], text: "pricing notes", sent: now)
        let formatter = TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US"))
        let make = { (standing: SearchHitStanding) in
            SearchPageCardView(
                result: SearchMessageResult(
                    record: record, score: 1, matches: [], senderName: "Sara Chen", context: .room(name: "old-launch", mark: .publicRoom), standing: standing),
                now: now, style: RelativeTimeStyle(formatter: formatter), formatter: formatter, locale: Locale(identifier: "en_US"))
        }

        // Act
        let left = make(SearchHitStanding(conversation: .left, event: .held))
        let joined = make(.current)

        // Assert
        #expect(!left.leftChip.isHidden)
        #expect(left.leftChip.stringValue == "Left")
        #expect(left.spoken.hasSuffix("you left this conversation"))
        #expect(joined.leftChip.isHidden)
        #expect(!joined.spoken.contains("you left"))
    }

    /// Mistake: a hit from a public conversation the person never joined looking like one they are in, or like one they
    /// left (owner 2026-11-22: "clearly marked as not joined").
    @Test func aHitFromAPublicConversationNotJoinedSaysNotJoined() throws {
        // Arrange
        let calendar = Self.calendar
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let record = SearchPageRecord(
            event: try EventId("$open:example.org"), room: try RoomId("!open:example.org"), sender: try UserId("@sara:example.org"), threadRoot: nil,
            kinds: [], text: "pricing notes", sent: now)
        let formatter = TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US"))

        // Act
        let card = SearchPageCardView(
            result: SearchMessageResult(
                record: record, score: 1, matches: [], senderName: "Sara Chen", context: .room(name: "open-design", mark: .publicRoom),
                standing: SearchHitStanding(conversation: .notJoined, event: .held)),
            now: now, style: RelativeTimeStyle(formatter: formatter), formatter: formatter, locale: Locale(identifier: "en_US"))

        // Assert
        #expect(!card.leftChip.isHidden)
        #expect(card.leftChip.stringValue == "Not joined")
        #expect(card.spoken.hasSuffix("a public conversation you haven't joined"))
        #expect(!card.spoken.contains("you left"))
    }

    /// Mistake: a replier known only by a name drawn as a picture coloured from that name (develop's rule: a person not
    /// known by a user ID is the neutral tile), or a known replier not drawn as their own picture.
    @Test func repliersShowTheirPictureOrTheNeutralTile() throws {
        // Arrange
        let calendar = Self.calendar
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let sara = try UserId("@sara:example.org")
        let record = SearchPageRecord(
            event: try EventId("$root:example.org"), room: try RoomId("!product:example.org"), sender: sara, threadRoot: nil, kinds: SearchMessageKinds([.thread]),
            text: "pricing plan", sent: now)
        let replies = SearchReplies(count: 2, last: now, repliers: [SearchSender(user: sara, name: "Sara Chen"), SearchSender(user: nil, name: "Ghost")])
        let formatter = TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US"))

        // Act
        let card = SearchPageCardView(
            result: SearchMessageResult(
                record: record, score: 1, matches: [], senderName: "Sara Chen", context: .room(name: "product", mark: .publicRoom), replies: replies),
            now: now, style: RelativeTimeStyle(formatter: formatter), formatter: formatter, locale: Locale(identifier: "en_US"))

        // Assert
        #expect(card.faces.map(\.content) == [.defaultAvatar(userID: sara), .personNotKnown])
    }

    /// A lone file has room for its share date and two files share the same row.
    @Test(arguments: [1, 2])
    func attachmentColumnsUseAllAvailableSpace(fileCount: Int) throws {
        // Arrange
        let card = try Self.fileResultCard(fileCount: fileCount)

        // Act
        let width: CGFloat = 620
        card.setFrameSize(CGSize(width: width, height: card.height(forWidth: width)))
        card.layoutSubtreeIfNeeded()
        let files = card.subviews.compactMap { $0 as? SearchPageFileCard }
        let first = try #require(files.first)

        // Assert
        #expect(files.count == fileCount)
        #expect(first.shared.stringValue.contains("2020"))
        if fileCount == 1 {
            #expect(first.frame.width == 360)
            #expect(first.shared.frame.width >= first.shared.intrinsicContentSize.width)
        } else if let second = files.last {
            #expect(second.frame.minX - first.frame.maxX == SearchPageMetrics.attachmentTop)
            #expect(first.frame.width == second.frame.width)
            #expect(second.frame.maxX <= card.bounds.maxX)
        }
    }

    /// Activating the overflow control reveals the remaining files without selecting the surrounding result.
    @Test func attachmentOverflowHasItsOwnReachableAction() throws {
        // Arrange
        let card = try Self.fileResultCard(fileCount: 3)
        let width: CGFloat = 420
        card.setFrameSize(CGSize(width: width, height: card.height(forWidth: width)))
        card.layoutSubtreeIfNeeded()
        let action = try #require(card.subviews.compactMap { $0 as? SearchPageLink }.first { !$0.isHidden })
        let inside = card.bounds.contains(action.frame)
        let hit = card.hitTest(CGPoint(x: action.frame.midX, y: action.frame.midY))
        var chosen = false
        var grew = 0
        card.clicked = { _ in chosen = true }
        card.grew = { grew += 1 }

        // Act
        action.performClick(nil)
        card.setFrameSize(CGSize(width: width, height: card.height(forWidth: width)))
        card.layoutSubtreeIfNeeded()
        let visible = card.subviews.compactMap { $0 as? SearchPageFileCard }.filter { !$0.isHidden }

        // Assert
        #expect(inside && hit === action)
        #expect(action.isHidden && grew == 1 && !chosen)
        #expect(visible.map(\.file.name) == ["Notes 1.pdf", "Notes 2.pdf", "Notes 3.pdf"])
        #expect(visible.allSatisfy { card.bounds.contains($0.frame) })
        #expect(visible.last?.frame.minY == visible.first.map { $0.frame.maxY + SearchPageMetrics.attachmentTop })
    }

    /// A remote preview that never enters the shared transcript row.
    private static func fileResultCard(fileCount: Int) throws -> SearchPageCardView {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let sender = try UserId("@river:example.org")
        let locale = Locale(identifier: "en_US")
        let formatter = TimeFormatter(calendar: Self.calendar, locale: locale)
        let record = SearchPageRecord(
            event: try EventId("$files:example.org"), room: try RoomId("!reading:example.org"), sender: sender, threadRoot: nil,
            kinds: SearchMessageKinds([.file]), text: "Field notes", sent: Date(timeIntervalSince1970: 1_600_000_000))
        let result = SearchMessageResult(
            record: record, score: 1, matches: [], senderName: "River", context: .room(name: "reading", mark: .publicRoom),
            files: (1...fileCount).map { SearchAttachment(name: "Notes \($0).pdf", kind: .document) })
        return SearchPageCardView(result: result, now: now, style: RelativeTimeStyle(formatter: formatter), formatter: formatter, locale: locale)
    }

    /// Search measures the thread summary like a conversation, even before any replier is known.
    @Test(arguments: [false, true])
    func searchThreadSummaryUsesConversationMetrics(hasRepliers: Bool) throws {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let sender = try UserId("@sender:example.org")
        let locale = Locale(identifier: "en_US")
        let formatter = TimeFormatter(calendar: Self.calendar, locale: locale)
        let record = SearchPageRecord(
            event: try EventId("$root:example.org"), room: try RoomId("!notes:example.org"), sender: sender, threadRoot: nil,
            kinds: SearchMessageKinds([.thread]), text: "A note", sent: now)
        let repliers = hasRepliers ? [SearchSender(user: sender, name: "Sender"), SearchSender(user: nil, name: "Unknown")] : []
        let result = SearchMessageResult(
            record: record, score: 1, matches: [], senderName: "Sender", context: .room(name: "notes", mark: .publicRoom),
            replies: SearchReplies(count: 2, last: now, repliers: repliers))
        let card = SearchPageCardView(result: result, now: now, style: RelativeTimeStyle(formatter: formatter), formatter: formatter, locale: locale)

        // Act
        let width: CGFloat = 420
        card.setFrameSize(NSSize(width: width, height: card.height(forWidth: width)))
        card.layout()
        let last = try #require(card.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("Last reply") })

        // Assert
        #expect(card.replies.font == FabricFont.font(.replyCount) && last.font == FabricFont.font(.lastReply))
        #expect(card.replies.frame.width > 0 && last.frame.width > 0)
        #expect(last.frame.minX - card.replies.frame.maxX == FabricMetric[.repliesGap])
        #expect(abs(card.replies.frame.midY - last.frame.midY) <= 0.5)
        #expect(card.replies.frame.midY == card.body.frame.maxY + SearchPageMetrics.attachmentTop + RowInteractionsLayout.repliesHeight / 2)
        if hasRepliers {
            let first = try #require(card.faces.first)
            let second = try #require(card.faces.last)
            #expect(card.faces.allSatisfy { $0.frame.size == NSSize(width: 24, height: 24) })
            #expect(card.faces.allSatisfy { $0.frame.midY == card.replies.frame.midY })
            #expect(second.frame.minX - first.frame.maxX == FabricMetric[.repliersGap])
            #expect(card.replies.frame.minX - second.frame.maxX == FabricMetric[.repliesGap])
        }
    }

    /// V3N-5 and V3N-8: the From picker stays above the results it filters. Checking a person in it searches again, and
    /// the new cards were added to the page over the open picker, so its rows vanished under them, the chosen person
    /// included, and the picker looked cut off flat at the cards' edge. Fails if a card or row added after the picker
    /// opened lies above it, or if a click at its first row reaches anything but the picker.
    @Test func thePickerStaysAboveTheResultsItFilters() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)
        let chip = try #require(page.chips.first { $0.role == .from })
        page.openFacet(.people, under: chip)
        await page.model.settled()
        let picker = try #require(page.popover)
        picker.layoutSubtreeIfNeeded()
        let first = try #require(picker.rows.first)

        // Act
        picker.checked(first.value.value, true)
        await page.model.settled()
        await Self.shown(page)
        page.view.layoutSubtreeIfNeeded()
        let shownPicker = try #require(page.popover)
        let row = try #require(shownPicker.rows.first)
        let centre = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: page.document)
        let clip = try #require((page.view as? NSScrollView)?.contentView)
        let hit = page.document.hitTest(page.document.convert(centre, to: clip))

        // Assert
        #expect(page.document.subviews.last === shownPicker, "\(page.document.subviews.suffix(3).map { type(of: $0) })")
        #expect(hit.map { $0 === shownPicker || $0.isDescendant(of: shownPicker) } == true, "\(String(describing: hit))")
    }

    /// C-195: Tab and Shift-Tab in the From picker's field keep the keyboard in the picker, which stays open; they never
    /// hand it to the next view of the window (the toolbar's search field, whose focus closed the picker and opened its
    /// suggestions). Fails if either key moves the keyboard outside the picker or closes it.
    @Test func tabInThePickerKeepsTheKeyboardThere() async throws {
        // Arrange
        let page = try Self.loadedPage()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = page.view
        let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        window.contentView?.addSubview(other)
        defer { window.close() }
        await Self.shown(page)
        let chip = try #require(page.chips.first { $0.role == .from })
        page.openFacet(.people, under: chip)
        await page.model.settled()
        let picker = try #require(page.popover)
        window.autorecalculatesKeyViewLoop = true
        window.recalculateKeyViewLoop()

        // Act
        window.makeFirstResponder(picker.field)
        let editor = try #require(picker.field.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        let afterTab = (window.firstResponder as? NSView).map { $0 === picker || $0.isDescendant(of: picker) } ?? false
        window.makeFirstResponder(picker.field)
        (picker.field.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        let afterBacktab = (window.firstResponder as? NSView).map { $0 === picker || $0.isDescendant(of: picker) } ?? false

        // Assert
        #expect(afterTab, "Tab moved the keyboard to \(String(describing: window.firstResponder))")
        #expect(afterBacktab, "Shift-Tab moved the keyboard to \(String(describing: window.firstResponder))")
        #expect(page.popover === picker)
    }

    /// Mistake: the popovers thinner than Slack's (`search/038`, at 0.9): 270 wide, 30 pt rows, the field 32 tall, the
    /// checkbox, picture and name at 24, 47 and 74.
    @Test func thePopoversAreAtSlacksMeasure() async throws {
        // Arrange
        let page = try Self.loadedPage()
        await Self.shown(page)
        let chip = try #require(page.chips.first { $0.role == .from })

        // Act
        page.openFacet(.people, under: chip)
        await page.model.settled()
        let popover = try #require(page.popover)
        popover.layoutSubtreeIfNeeded()
        let row = try #require(popover.rows.first)
        row.layoutSubtreeIfNeeded()

        // Assert
        #expect(popover.frame.width == 270)
        #expect(popover.frame.minY == chip.frame.maxY + 4)
        #expect(popover.field.frame == CGRect(x: 20, y: 16, width: 230, height: 32))
        #expect(popover.rows.allSatisfy { $0.frame.height == 30 && $0.frame.width == 270 })
        #expect(row.checkbox.frame.minX + 2 == 24)
        #expect(row.subviews.map(\.frame.minX).contains(47))
        #expect(row.subviews.map(\.frame.minX).contains(74))
    }

    // MARK: Support

    /// `text` without the isolation marks the strings put around every value they insert (U+2068, U+2069): the words
    /// are the table's; that the marks are there is the strings' own check.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// `sentence` with its words plain.
    static func plain(_ sentence: SearchCoverageSentence) -> SearchCoverageSentence {
        SearchCoverageSentence(text: plain(sentence.text), link: sentence.link, spinner: sentence.spinner)
    }

    /// UTC.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// A page over the stand-in's company that searched "pricing", laid out 900 by 700, its pages ranked as `ranked`.
    static func loadedPage(
        ranked: SearchRankingBound = .everyMatch, filters: SearchHonouredFilters = .every, sorts: [SearchPageSort] = SearchPageSort.allCases,
        avatars: (any RoomAvatarImages)? = nil
    ) throws -> SearchResultsPageController {
        let calendar = calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        var corpus = try SearchStandInCorpus.company(today: today, calendar: calendar)
        corpus.ranked = ranked
        let model = SearchPageModel(source: SearchStandInSource(corpus: corpus, sorts: sorts, filters: filters), today: { today }, calendar: calendar)
        let page = SearchResultsPageController(model: model, avatars: avatars)
        page.locale = Locale(identifier: "en_US")
        page.view.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        model.search("pricing")
        return page
    }

    /// Waits for the page's first results and shows them now (the page follows its model on the next turn).
    static func shown(_ page: SearchResultsPageController) async {
        await until { if case .shown = page.model.state { true } else { false } }
        page.refresh()
    }

    /// Waits, woken by the page's observations, until `done` holds.
    static func until(_ done: @escaping @MainActor () -> Bool) async {
        while !done() {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = done()
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

/// Hears which messages the results page asks its store for, and holds none of them.
private struct AskedSearchItems: SearchMessageItemReading {
    /// Where each ask's events go.
    let asks: AsyncStream<[EventId]>.Continuation

    /// Records the asked events; nothing is on this Mac.
    func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem] {
        asks.yield(records.map(\.event))
        return [:]
    }
}

/// A decoded file picture for the page's file rows: one colour, drawn by the component gallery.
@MainActor
private enum SearchFileLeadGalleryPicture {
    /// A 36 pt orange picture.
    static func make() throws -> CGImage? {
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 36, height: 36), appearance: .light) { _ in
            let fill = NSBox()
            fill.boxType = .custom
            fill.borderWidth = 0
            fill.fillColor = NSColor(srgbRed: 0.92, green: 0.45, blue: 0.1, alpha: 1)
            fill.titlePosition = .noTitle
            return fill
        })
        return bitmap.cgImage
    }
}

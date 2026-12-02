import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSearch
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestSearchQuality
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The new results page (DESIGN.md 3.6.8.3, C64 when built) in the assembled window, light and dark, over the stand-in
/// source and the yardstick's generated company (10,000 messages): the question "search" at the usual and the
/// minimum width, and at 1,280 and 960, where the results take the list pane's place (3.6.8.3); a question whose first hits carry files and a thread's replies; three filters chosen as a hit has
/// them; and the From and In popovers open. The dark pages are written beside Slack's `search/022` and `search/023`,
/// the light popovers beside `search/038` and `search/036`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPageRenders {
    /// Every screen renders light and dark; the column keeps to its width and margins; the filters are written into the
    /// field and name their values; the popovers list their values.
    @Test func resultsPageScreens() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-page")
        let company = try SearchPageCompany.corpus()
        let corpus = try SearchPageCompany.standIn(company)
        let source = SearchStandInSource(corpus: corpus)
        let (query, hit, toggle) = try await Self.filterExample(in: company, source: source)
        let attached = try await Self.attachmentsExample(in: company, source: source)

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, _ in
            let window = try #require(scene.composition.window)
            let page = try await Self.open(query, over: corpus, now: SearchPageCompany.now(of: company), in: window, scene: scene)
            var outputs = try await SearchRenders.render("page-unfiltered", in: scene, into: folder)
            let wide = Self.column(of: page)
            let fullWidthHeader = Self.headerFits(page)
            outputs += try await SearchRenders.render("page-unfiltered", in: scene, into: folder, size: Self.minimum)
            let narrow = Self.column(of: page)
            let minimumWidthHeader = Self.headerFits(page)
            outputs += try await SearchRenders.render("page-unfiltered", in: scene, into: folder, size: Self.medium)
            outputs += try await SearchRenders.render("page-unfiltered", in: scene, into: folder, size: SearchRenders.narrow)
            outputs += try await Self.search(attached, on: page, scene: scene, state: "page-files-and-replies", folder: folder)
            try await Self.search(query, on: page, scene: scene)
            let place = try #require(corpus.rooms.first { $0.room == hit.record.room })
            await scene.operate("page.filters") {
                page.model.check(.from, hit.record.sender.rawValue, on: true)
                page.model.check(.in, place.clause, on: true)
                page.model.toggle(toggle)
            }
            try await scene.settle("the filtered results") {
                if case .shown(let shown) = page.model.state { page.model.isOn(toggle) && shown.request.text == page.model.text.text && !page.cards.isEmpty } else { false }
            }
            try await scene.settle("the names of the filters' values") { page.model.names[hit.record.sender.rawValue] != nil }
            await scene.operate("page.refresh") { page.refresh() }
            outputs += try await SearchRenders.render("page-filtered", in: scene, into: folder)
            let chips = page.chips.map { Self.plain($0.words) }
            let field = window.searchField.field.stringValue
            await scene.operate("page.clear") { page.model.clearFilters() }
            try await scene.settle("the unfiltered results") { !page.model.text.hasFilters && !page.cards.isEmpty }
            var popovers: [String: Int] = [:]
            for (role, facet, state) in [(SearchChipRole.from, SearchFilterFacet.people, "page-from-popover"), (.in, .conversations, "page-in-popover")] {
                let chip = try #require(page.chips.first { $0.role == role })
                await scene.operate("page.popover") { page.openFacet(facet, under: chip) }
                try await scene.settle("the popover's values") { (page.popover?.rows.count ?? 0) > 0 }
                popovers[state] = page.popover?.rows.count
                outputs += try await SearchRenders.render(state, in: scene, into: folder)
                await scene.operate("page.closePopover") { page.closePopover() }
            }
            return (outputs, chips, field, place, wide, narrow, popovers, fullWidthHeader, minimumWidthHeader)
        }

        // Assert
        let (outputs, chips, field, place, wide, narrow, popovers, fullWidthHeader, minimumWidthHeader) = run.value
        #expect(outputs.count == 16)
        #expect(fullWidthHeader)
        #expect(minimumWidthHeader)
        for output in outputs {
            let render = output.sidecar.render
            switch (render.state, render.appearance) {
            case ("page-unfiltered", .dark) where render.size == .standard:
                try CallReplica.sideBySide(output, reference: "search/022-results-messages-unfiltered-dark.png")
            case ("page-filtered", .dark): try CallReplica.sideBySide(output, reference: "search/023-results-messages-filters-active-dark.png")
            case ("page-from-popover", .light): try CallReplica.sideBySide(output, reference: "search/038-filters-from-dropdown-open-light.png")
            case ("page-in-popover", .light): try CallReplica.sideBySide(output, reference: "search/036-filters-in-dropdown-open-light.png")
            default: break
            }
        }
        let inset = WorkspaceCollectionMetrics.inset
        #expect(wide.width == WorkspaceCollectionMetrics.detailedWidth - 2 * inset)
        #expect(wide.left == inset && wide.right >= inset)
        #expect(narrow.left == inset && narrow.right >= inset - 1)
        #expect(chips.contains("From \(hit.senderName)"))
        #expect(chips.contains("In \(place.shownName)"))
        #expect(field.hasPrefix(query) && field.contains("from:\(hit.record.sender.rawValue)"))
        #expect(field.hasSuffix(toggle == .inThread ? "is:thread" : "has:link"))
        #expect(popovers["page-from-popover"] == SearchFacetPopover.mostRows)
        #expect((popovers["page-in-popover"] ?? 0) > 0)
    }

    /// The category menu starts the filter row. The count and sort share the summary line.
    private static func headerFits(_ page: SearchResultsPageController) -> Bool {
        let column = page.titleLabel.frame
        guard let firstFilter = page.chips.first else {
            return false
        }
        let category = page.categoryPicker.frame
        return page.categoryPicker.itemArray.filter { !$0.isHidden }.count == 4
            && category.width > 0 && category.minX == column.minX && category.maxX <= column.maxX
            && category.minY == firstFilter.frame.minY && category.maxX < firstFilter.frame.minX
            && page.sortButton.frame.minY == page.countLine.frame.minY
            && page.countLine.frame.maxX < page.sortButton.frame.minX
            && page.sortButton.frame.maxX <= column.maxX
            && page.countLine.frame.minX == column.minX
    }

    /// A window 1,280 wide, where the list pane would fit beside the results.
    static let medium = DesignSize(width: 1_280, height: 800)

    /// The page's states (3.6.8.6) render light and dark in the window: loading with its skeleton cards, nothing found,
    /// nothing found while history still downloads, the index unable to answer, and a filter that names nobody. The
    /// held answer of the loading state waits at a tracked gate (`ClockFreeLatch`), so the scene rests while it is held:
    /// an untracked wait there kept the scene busy for good, and the render never rested.
    @Test func resultsPageStates() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-page")
        let company = try SearchPageCompany.corpus()
        let corpus = try SearchPageCompany.standIn(company)
        let gate = ClockFreeLatch()
        let source = SearchStandInSource(corpus: corpus) { request throws(SearchPageFailure) in
            if request.text == "launch plan" {
                await gate.pass()
            } else if request.text == "budget review" {
                throw .unavailable
            }
        }
        let now = SearchPageCompany.now(of: company)
        let calendar = SearchPageCompany.calendar
        let march = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 12)))

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, _ in
            let window = try #require(scene.composition.window)
            await scene.operate("page.use") {
                window.useSearchResultsPage(source: source, today: { now }, calendar: calendar)
            }
            await scene.operate("page.loading") { window.search?.search(for: "launch plan") }
            let page = try #require(window.search?.page)
            try await scene.settle("the skeleton cards") { page.skeletons.count == 3 }
            var outputs = try await SearchRenders.render("page-loading", in: scene, into: folder)
            var words: [String: String] = [:]
            for (query, coverage, state) in [
                ("zzqqxx", SearchCoverageFacts.complete, "page-empty"),
                ("zzqqxx", SearchCoverageFacts(downloading: SearchShortHistory(oldest: march, conversations: 3)), "page-empty-downloading"),
                ("budget review", .complete, "page-unavailable"),
                ("from:@nobodyatall pricing", .complete, "page-unresolved"),
            ] {
                await scene.operate("page.state") {
                    page.model.coverage = coverage
                    window.search?.search(for: query)
                }
                try await scene.settle("the page of \(query)") {
                    switch page.model.state {
                    case .shown(let shown): shown.request.text == query
                    case .failed(let request): request.text == query
                    case .idle, .loading: false
                    }
                }
                await scene.operate("page.refresh") { page.refresh() }
                words[state] = Self.plain(page.emptyTitle.stringValue)
                outputs += try await SearchRenders.render(state, in: scene, into: folder)
            }
            gate.open()
            return (outputs, words)
        }

        // Assert
        let (outputs, words) = run.value
        #expect(outputs.count == 10)
        #expect(words["page-empty"] == "Nothing turned up")
        #expect(words["page-empty-downloading"] == "No matches so far")
        #expect(words["page-unavailable"] == Self.plain(L10n.searchPageQueryUnavailable(query: UserText("budget review"))))
        #expect(words["page-unresolved"] == "No person named “@nobodyatall”")
    }

    /// The owner's report of 2026-11-24: results from today, yesterday, earlier this year and another year, a long one,
    /// a reply in a thread, a direct message and one with inline code and a link, light and dark, at 1,200 by 800. The
    /// results are drawn from their records (this Mac holds none of them), and Ava's show her photo (LEAD-2).
    /// Mistake: a card drawn by another design than the others (its picture, name or date elsewhere), a date without
    /// its day, or Ava's cards drawn with the default avatar.
    @Test func everyResultIsOneCardWithItsDate() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-page")
        let calendar = SearchPageCompany.calendar

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, seeded in
            let window = try #require(scene.composition.window)
            let photo = try #require(seeded.avatars[.ava])
            let (corpus, now) = try Self.resultCardCorpus(avaPhoto: try MxcUri(photo))
            let page = try await Self.open("pricing", over: corpus, now: now, in: window, scene: scene, calendar: calendar)
            try await scene.settle("every card's row") { page.cards.count == 8 && page.cards.allSatisfy(\.drawsRow) }
            try await scene.settle("Ava's photo on her cards") { Self.avaShown(on: page) == 4 }
            let outputs = try await SearchRenders.render("page-result-cards", in: scene, into: folder, size: Self.cardsSize)
            let heads = page.cards.map { card in
                let row = card.row
                let name = row.drawnLines.first { $0.style == .sender }
                let date = row.drawnLines.first { $0.frame == row.timeToolTip?.frame }
                return (avatar: row.avatarFrame, name: name?.frame, date: date?.text ?? "", dateFrame: date?.frame)
            }
            return (outputs, heads)
        }

        // Assert
        let (outputs, heads) = run.value
        #expect(outputs.count == 2)
        let first = try #require(heads.first)
        #expect(heads.allSatisfy { $0.avatar == first.avatar && $0.name?.minX == first.name?.minX && $0.dateFrame?.minY == first.dateFrame?.minY })
        let dates = Set(heads.map { Self.plain($0.date) })
        #expect(dates.isSuperset(of: ["Today at 11:22\u{202F}AM", "Yesterday at 8:45\u{202F}AM", "Jun 15th at 5:51\u{202F}PM", "Jun 15th, 2025 at 5:51\u{202F}PM"]), "\(dates)")
        #expect(dates.allSatisfy { $0.contains(" at ") }, "\(dates)")
    }

    /// How many of Ava's cards on `page` show a photo as her picture.
    static func avaShown(on page: SearchResultsPageController) -> Int {
        page.cards.filter { card in card.result.record.sender.rawValue == "@ava:example.org" && Self.showsPhoto(card.row.avatarContent) }.count
    }

    /// Whether `content` is a photo.
    static func showsPhoto(_ content: AvatarContent?) -> Bool {
        guard case .photo = content else {
            return false
        }
        return true
    }

    /// The window the result cards are rendered in.
    static let cardsSize = DesignSize(width: 1_200, height: 800)

    /// The owner's seeded set of 2026-11-24, today being 16 November 2026 at noon in the company's calendar, Ava pictured
    /// by `avaPhoto`.
    static func resultCardCorpus(avaPhoto: MxcUri?) throws -> (SearchStandInCorpus, Date) {
        let calendar = SearchPageCompany.calendar
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let at = { (year: Int, month: Int, day: Int, hour: Int, minute: Int) in
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? now
        }
        let ava = try UserId("@ava:example.org")
        let ben = try UserId("@ben:example.org")
        let rooms = [
            SearchStandInRoom(room: try RoomId("!design:example.org"), name: "design-review", alias: "design-review", face: .room, anyoneMayJoin: false, members: 8, encrypted: true),
            SearchStandInRoom(room: try RoomId("!sales:example.org"), name: "sales", alias: "sales", face: .room, anyoneMayJoin: true, members: 12, encrypted: false),
            SearchStandInRoom(room: try RoomId("!ben:example.org"), name: "Ben Okafor", alias: "", face: .person(ben), anyoneMayJoin: false, members: 2, encrypted: true),
        ]
        let filler = Array(repeating: "The quarterly review covers every region, the sales scripts and the support macros.", count: 6)
            .joined(separator: " ")
        let messages = try [
            ("$today", 0, at(2026, 11, 16, 11, 22), "Quarterly pricing review is done.", ThreadSelection.main, ava),
            ("$yesterday", 1, at(2026, 11, 15, 8, 45), "pricing for the north region", .main, ben),
            ("$june", 0, at(2026, 6, 15, 17, 51), "The pricing deck is ready.", .main, ava),
            ("$lastyear", 1, at(2025, 6, 15, 17, 51), "Old pricing notes from the offsite.", .main, ben),
            ("$long", 0, at(2026, 11, 2, 9, 0), "\(filler) The new pricing starts in September.", .main, ava),
            ("$reply", 1, at(2026, 11, 10, 15, 5), "Agreed on the pricing for renewals.", .thread(root: try EventId("$root")), ben),
            ("$direct", 2, at(2026, 11, 12, 13, 30), "Can you check the pricing sheet?", .main, ben),
            ("$code", 0, at(2026, 10, 1, 10, 0), "Run `make pricing` and see https://example.com/plan", .main, ava),
        ].map { event, room, sent, text, thread, sender in
            SearchStandInMessage(event: try EventId(event), room: rooms[room].room, sender: sender, sent: sent, text: text, thread: thread, direct: room == 2)
        }
        let people = [SearchStandInPerson(user: ava, name: "Ava Chen", photo: avaPhoto), SearchStandInPerson(user: ben, name: "Ben Okafor")]
        return (SearchStandInCorpus(me: ava, people: people, rooms: rooms, messages: messages, calendar: calendar), now)
    }

    /// Records the active facet editor and its choices through short, pending, empty and reordered results.
    @Test func compactFacetAndInvalidDateScreens() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-page")
        let calendar = SearchPageCompany.calendar
        let today = Date(timeIntervalSince1970: 1_700_000_000)
        let corpus = try SearchStandInCorpus.company(today: today, calendar: calendar)
        let delay = ClockFreeLatch()
        let source = FacetRenderSource(inner: SearchStandInSource(corpus: corpus), delay: delay)
        let invalidDate = "on:2026-99-99"

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, _ in
            defer { delay.open() }
            let window = try #require(scene.composition.window)
            await scene.operate("page.facetSource") {
                window.useSearchResultsPage(source: source, today: { today }, calendar: calendar)
            }
            await scene.operate("page.facetResults") { window.search?.search(for: "pricing") }
            let page = try #require(window.search?.page)
            try await scene.settle("the facet fixture's results") { !page.cards.isEmpty }
            let inside = try #require(page.chips.first { $0.role == .in })
            await scene.operate("page.compactIn") { page.openFacet(.conversations, under: inside) }
            let compact = try #require(page.popover)
            try await scene.settle("ten room choices") { compact.rows.count == SearchFacetPopover.mostRows }
            var outputs = try await SearchRenders.render("facet-compact-in", in: scene, into: folder, size: Self.minimum)
            let height = compact.choiceViewport.documentView?.bounds.height ?? 0
            let scrolls = compact.choiceViewport.documentVisibleRect.height < height

            let from = try #require(page.chips.first { $0.role == .from })
            await scene.operate("page.compactFrom") { page.openFacet(.people, under: from) }
            let picker = try #require(page.popover)
            await Self.type("r", in: picker, scene: scene)
            try await scene.settle("the held facet answer") { delay.heldCount == 1 && picker.lookupStatus != nil }
            outputs += try await SearchRenders.render("facet-lookup-pending", in: scene, into: folder, size: Self.minimum)
            let pending = picker.lookupStatus

            await Self.type("river", in: picker, scene: scene)
            try await scene.settle("the newer facet answer") { picker.rows.map(\.value.name) == ["River"] }
            outputs += try await SearchRenders.render("facet-lookup-newer", in: scene, into: folder, size: Self.minimum)
            delay.open()
            await page.model.settled()
            outputs += try await SearchRenders.render("facet-lookup-after-older-reply", in: scene, into: folder, size: Self.minimum)
            let afterOlder = picker.rows.map(\.value.name)

            await Self.type("missing", in: picker, scene: scene)
            try await scene.settle("the empty facet answer") { picker.lookupStatus == "Nothing turned up" }
            outputs += try await SearchRenders.render("facet-lookup-empty", in: scene, into: folder, size: Self.minimum)
            let empty = picker.rows.isEmpty && picker.field.stringValue == "missing"

            let more = try #require(page.chips.first { $0.role == .more })
            var opened: [SearchModifier] = []
            for (modifier, state) in [(SearchModifier.with, "facet-more-with"), (.mentions, "facet-more-mentions")] {
                await scene.operate("page.moreFacet") { page.openFacet(.people, writing: modifier, under: more) }
                let named = try #require(page.popover)
                try await scene.settle("the named filter's choices") { !named.rows.isEmpty }
                outputs += try await SearchRenders.render(state, in: scene, into: folder, size: Self.minimum)
                opened.append(named.modifier)
            }
            let committed = page.model.text.text
            try await SearchRenders.type(invalidDate, in: window, scene: scene)
            outputs += try await SearchRenders.render("field-invalid-date", in: scene, into: folder, size: Self.minimum)
            let toolbar = window.searchField.driver.panel.content
            let previousTitle = page.titleLabel.stringValue
            try await SearchRenders.type("on:2026-11-16", in: window, scene: scene)
            let restoredTitle = page.titleLabel.stringValue
            return (outputs, scrolls, pending, afterOlder, empty, opened, committed, toolbar, previousTitle, restoredTitle)
        }

        // Assert
        let (outputs, scrolls, pending, afterOlder, empty, opened, committed, toolbar, previousTitle, restoredTitle) = run.value
        #expect(outputs.count == 16)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
        #expect(scrolls && pending == "Looking up people…" && afterOlder == ["River"] && empty)
        #expect(opened == [.with, .mentions] && committed == "pricing")
        #expect(toolbar.rows.isEmpty && toolbar.sections.compactMap(\.notice) == [.unreadableDate("2026-99-99")])
        #expect(previousTitle == L10n.searchResultsPreviousTitle(query: UserText("pricing")))
        #expect(restoredTitle == L10n.searchResultsTitle(query: UserText("pricing")))
    }

    /// Changes the native facet field using the same AppKit delegate route as typing.
    private static func type(_ text: String, in picker: SearchFacetPopover, scene: DesignScene) async {
        await scene.operate("page.typeFacet") {
            picker.field.stringValue = text
            picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.field))
        }
    }

    /// The window's smallest size (3.3).
    static let minimum = DesignSize(width: 760, height: 480)

    /// The first card's column: its width and the space each side of it in the page.
    static func column(of page: SearchResultsPageController) -> (width: CGFloat, left: CGFloat, right: CGFloat) {
        guard let card = page.cards.first else {
            return (0, 0, 0)
        }
        let width = page.document.bounds.width
        return (card.frame.width, card.frame.minX, width - card.frame.maxX)
    }

    /// The question "search", else the first graded question without filters (the screen chooses its own), with a hit in a thread (In a Thread) or, failing that,
    /// with a link (Has a Link): the question, that hit and the toggle, so the three filters chosen from the hit still
    /// list it.
    static func filterExample(in company: Corpus, source: SearchStandInSource) async throws -> (String, SearchMessageResult, SearchQuickToggle) {
        let plain = company.queries.filter { !SearchFilterText($0.text).hasFilters }
        for question in plain.filter({ $0.text == "search" }) + plain {
            let hits = try await messages(question.text, source: source)
            if let hit = hits.first(where: { $0.record.kinds.contains(.thread) }) {
                return (question.text, hit, .inThread)
            }
            if let hit = hits.first(where: { $0.record.kinds.contains(.link) }) {
                return (question.text, hit, .hasLink)
            }
        }
        throw CorpusFailure.unknownName("no question has a hit in a thread or with a link")
    }

    /// A word whose first three hits hold one with files and one with a thread's replies: from a word index over the
    /// corpus, the rarest words found both in a message with files and in a thread's root with replies, each checked by
    /// one search (the stand-in also matches other forms of a word).
    static func attachmentsExample(in company: Corpus, source: SearchStandInSource) async throws -> String {
        let roots = Set(company.messages.compactMap(\.threadRoot))
        var index: [String: (count: Int, files: Bool, replies: Bool)] = [:]
        for message in company.messages {
            let words = Set(message.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 5 })
            for word in words {
                var entry = index[word] ?? (0, false, false)
                entry.count += 1
                entry.files = entry.files || !message.attachments.isEmpty
                entry.replies = entry.replies || roots.contains(message.id)
                index[word] = entry
            }
        }
        // Words with three to ten messages first, so the screen holds several cards; then the rarest.
        let candidates = index.filter { $0.value.files && $0.value.replies }.sorted { left, right in
            let leftFew = (3...10).contains(left.value.count)
            let rightFew = (3...10).contains(right.value.count)
            return leftFew != rightFew ? leftFew : (left.value.count, left.key) < (right.value.count, right.key)
        }
        for (word, _) in candidates.prefix(12) {
            let first = try await messages(word, source: source).prefix(3)
            if first.contains(where: { !$0.files.isEmpty }), first.contains(where: { $0.replies != nil }) {
                return word
            }
        }
        throw CorpusFailure.unknownName("no word's first hits hold files and replies")
    }

    /// The message hits of `text`'s first page, most relevant first.
    static func messages(_ text: String, source: SearchStandInSource) async throws -> [SearchMessageResult] {
        try await source.page(SearchPageRequest(text: text, kind: .messages, sort: .relevance)).items.compactMap {
            if case .message(let hit) = $0 { hit } else { nil }
        }
    }

    /// Puts the new page in the window over `corpus`, dated at `now` in the corpus's calendar, and searches `query`.
    static func open(
        _ query: String, over corpus: SearchStandInCorpus, now: Date, in window: MainWindowController, scene: DesignScene,
        calendar: Calendar = SearchPageCompany.calendar
    ) async throws -> SearchResultsPageController {
        await scene.operate("page.use") {
            window.useSearchResultsPage(source: SearchStandInSource(corpus: corpus), today: { now }, calendar: calendar)
        }
        await scene.operate("page.search") {
            window.search?.search(for: query)
        }
        let page = try #require(window.search?.page)
        try await scene.settle("the results of \(query)") { !page.cards.isEmpty }
        return page
    }

    /// `text` without the isolation marks the strings put around inserted values.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// Searches `query` from the window, as Return in the field does, and waits for its cards.
    static func search(_ query: String, on page: SearchResultsPageController, scene: DesignScene) async throws {
        let window = try #require(scene.composition.window)
        await scene.operate("page.search") { window.search?.search(for: query) }
        try await scene.settle("the results of \(query)") {
            if case .shown(let shown) = page.model.state { shown.request.text == query && !page.cards.isEmpty } else { false }
        }
    }

    /// Searches `query` and renders the page as `state`.
    static func search(_ query: String, on page: SearchResultsPageController, scene: DesignScene, state: String, folder: RenderRunFolder)
        async throws -> [RenderOutput]
    {
        try await search(query, on: page, scene: scene)
        return try await SearchRenders.render(state, in: scene, into: folder)
    }
}


/// Holds an older typed edit while the next one finishes, over the ordinary results and directory fixtures.
private struct FacetRenderSource: SearchResultsSource {
    /// The corpus used by the rest of the results gallery.
    let inner: SearchStandInSource
    /// Keeps the older edit's answer pending until the scene has captured its replacement.
    let delay: ClockFreeLatch

    /// The ordinary results for the committed query.
    func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        try await inner.page(request)
    }

    /// The category counts of the committed query.
    func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] {
        try await inner.counts(request)
    }

    /// Spelling suggestions from the same corpus.
    func corrections(of term: String) async -> [String] {
        await inner.corrections(of: term)
    }

    /// The short viewport has two groups, and an older people answer can arrive after the current one.
    func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchFacetValue] {
        if facet == .conversations && typed.isEmpty {
            return (1...10).map { index in
                SearchFacetValue(value: "#reading-\(index):example.org", name: "#reading-\(index)", mark: .room(.publicRoom), recent: index <= 2)
            }
        }
        if facet == .people && typed == "r", await delay.pass() == .opened {
            let person = try? UserId("@rowan:example.org")
            return person.map { [SearchFacetValue(value: $0.rawValue, name: "Rowan", mark: .person($0), recent: false)] } ?? []
        }
        if facet == .people && typed == "river" {
            let person = try? UserId("@river:example.org")
            return person.map { [SearchFacetValue(value: $0.rawValue, name: "River", mark: .person($0), recent: false)] } ?? []
        }
        if typed == "missing" { return [] }
        return await inner.values(of: facet, typed: typed, for: request)
    }
}

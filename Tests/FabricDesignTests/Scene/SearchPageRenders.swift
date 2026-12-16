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
/// them; and the From and In popovers open.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPageRenders {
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
            try await scene.settle("the skeleton cards") { page.skeletons.count == SkeletonPlaceholderRow.Placement.searchCards }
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

    /// Whether `content` is a photo.
    static func showsPhoto(_ content: AvatarContent?) -> Bool {
        guard case .photo = content else {
            return false
        }
        return true
    }

    /// The window the result cards are rendered in.
    static let cardsSize = DesignSize(width: 1_200, height: 800)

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

    /// The message hits of `text`'s first page, most relevant first.
    static func messages(_ text: String, source: SearchStandInSource) async throws -> [SearchMessageResult] {
        try await source.page(SearchPageRequest(text: text, kind: .messages, sort: .relevance)).items.compactMap {
            if case .message(let hit) = $0 { hit } else { nil }
        }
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

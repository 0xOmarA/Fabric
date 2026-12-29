import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStrings
import FabricTestSearch
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// The results page's states (DESIGN.md 3.6.8.6) in the words and looks of its table: loading, nothing found with the
/// coverage complete, while history still downloads and with filters chosen, the index unable to answer, and a filter
/// that names nobody. Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchPageStateTests {
    @Test(arguments: [false, true])
    func searchAcknowledgesTheQueryImmediatelyAndOnlyShowsPlaceholdersForASlowRead(slow: Bool) async throws {
        let time = ManualTimeSource()
        let gate = AnswerGate()
        let page = try Self.page(clock: TimeSourceInstantClock(time.timeSource)) { _ throws(SearchPageFailure) in await gate.pass() }

        page.model.search("pricing")
        page.refresh()
        let atOnce = (Self.plain(page.titleLabel.stringValue), page.chips.count, page.countLine.stringValue, page.skeletons.count)
        if slow {
            await time.advance(by: .milliseconds(151))
            await page.settled()
            #expect(!page.skeletons.isEmpty)
        }
        gate.open()
        await Self.until { if case .shown = page.model.state { true } else { false } }
        page.refresh()

        #expect(atOnce.0 == "Results for: pricing")
        #expect(atOnce.1 > 5)
        #expect(atOnce.2 == "Searching…")
        #expect(atOnce.3 == 0)
        #expect(page.skeletons.isEmpty)
        #expect(!page.cards.isEmpty)
    }

    /// A fast replacement goes directly from one answer to the next. If the read is still waiting
    /// after the loading delay, the previous heading and its cards give way together.
    @Test(arguments: [false, true])
    func replacingResultsSkipsTransientSkeletons(slow: Bool) async throws {
        let time = ManualTimeSource()
        let gate = AnswerGate()
        let page = try Self.page(clock: TimeSourceInstantClock(time.timeSource)) { request throws(SearchPageFailure) in
            if request.text == "pricng" { await gate.pass() }
        }
        page.model.search("pricing")
        await page.model.settled()
        page.refresh()
        let initial = page.cards.map(ObjectIdentifier.init)
        #expect(!initial.isEmpty)
        page.model.search("pricng")
        page.refresh()
        #expect(Self.plain(page.titleLabel.stringValue) == "Results for: pricing")
        #expect(page.cards.map(ObjectIdentifier.init) == initial && page.skeletons.isEmpty)
        if slow {
            await time.advance(by: .milliseconds(151))
            await page.settled()
            #expect(Self.plain(page.titleLabel.stringValue) == "Results for: pricng")
            #expect(page.cards.isEmpty && page.skeletons.count == 5)
        }
        gate.open()
        await page.model.settled()
        page.refresh()
        await time.advance(by: .milliseconds(200))
        await page.settled()
        #expect(!page.cards.isEmpty && page.skeletons.isEmpty)
        #expect(!page.correction.isHidden)
    }

    /// Applying a filter keeps the visible results during the read and offers Retry beside them on failure.
    @Test func aFilterRefreshDoesNotClearAnExistingResultsPage() async throws {
        let gate = AnswerGate()
        let failed = Mutex(false)
        let page = try Self.page { request throws(SearchPageFailure) in
            if request.text.contains("has:link") {
                await gate.pass()
                let first = failed.withLock { attempted in
                    defer { attempted = true }
                    return !attempted
                }
                if first { throw .unavailable }
            }
        }
        page.model.search("pricing")
        await Self.until { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        let previous = page.cards.map(ObjectIdentifier.init)

        page.model.search("pricing has:link")
        page.refresh()
        let during = page.cards.map(ObjectIdentifier.init)
        let label = page.countLine.stringValue
        let skeletons = page.skeletons.count
        gate.open()
        await Self.until { if case .failed = page.model.state { true } else { false } }
        page.refresh()
        let afterFailure = page.cards.map(ObjectIdentifier.init)
        let retry = try #require(page.note.links.first)
        let retryVisible = !page.note.isHidden && page.note.links.count == 1
        page.note.followed(retry.link)
        await Self.until {
            if case .shown(let shown) = page.model.state { shown.request.text == "pricing has:link" } else { false }
        }
        page.refresh()

        #expect(!previous.isEmpty && during == previous && afterFailure == previous)
        #expect(skeletons == 0 && label == "Searching…")
        #expect(retryVisible && page.note.isHidden)
        #expect(page.countLine.stringValue != label)
    }

    /// Mistake: an empty page in other words than the table's, "Nothing turned up" said alone while history still
    /// downloads (C5, C10) or while search still prepares this Mac's messages (C-399), or no way to clear filters that
    /// found nothing.
    @Test func nothingFoundSaysTheTablesWordsForEachCase() async throws {
        let calendar = Self.calendar
        let march = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 12)))

        let complete = try await Self.empty("zzqqxx")
        let downloading = try await Self.empty("zzqqxx", coverage: SearchCoverageFacts(downloading: SearchShortHistory(oldest: march, conversations: 3)))
        let preparing = try await Self.empty("zzqqxx", coverage: SearchCoverageFacts(indexingPercent: 89))
        let filtered = try await Self.empty("zzqqxx has:link")
        let dated = try await Self.empty("zzqqxx during:2024-03")
        let filterHint = filtered.emptyHint.stringValue
        let clearOffered = (!filtered.emptyButton.isHidden, filtered.emptyButton.title)
        filtered.emptyButton.performClick(nil)
        await Self.until { if case .shown(let shown) = filtered.model.state { shown.request.text == "zzqqxx" } else { false } }

        #expect(complete.emptyTitle.stringValue == "Nothing turned up")
        #expect(complete.emptyHint.stringValue == "You may want to try using different keywords, checking for typos, or adjusting filters.")
        #expect(complete.emptyTitle.font?.pointSize == 17)
        #expect(complete.emptyButton.isHidden)
        #expect(complete.note.isHidden)
        #expect(downloading.emptyTitle.stringValue == "No matches so far")
        #expect(downloading.emptyHint.stringValue == "Results update here as more messages become available.")
        #expect(!downloading.note.isHidden)
        #expect(downloading.note.frame.maxY <= downloading.emptyTitle.frame.minY)
        #expect(preparing.emptyTitle.stringValue == "No matches so far")
        #expect(!preparing.emptyHint.isHidden && !preparing.note.isHidden)
        #expect(filterHint == "Remove a filter to search more messages.")
        #expect(dated.emptyHint.stringValue == "Try a wider date range.")
        #expect(clearOffered.0)
        #expect(clearOffered.1 == "Clear Filters")
        #expect(filtered.model.text.text == "zzqqxx")
    }

    @Test func directoryResultsNeverAskToLoadOlderMessages() async throws {
        let room = try RoomId("!prints:example.org")
        let gap = SearchIncompleteConversation(room: room, name: "Print plates", limit: .notDownloaded, canLoadHistory: true)
        let page = try await Self.empty("zzqqxx", coverage: SearchCoverageFacts(
            downloading: SearchShortHistory(oldest: nil, conversations: 1), incomplete: [gap]))
        page.loadHistory = { _ in Issue.record("An empty directory search requested history"); return false }
        for kind in [SearchResultKind.people, .conversations, .files, .messages] {
            page.model.choose(kind)
            await SearchPageViewTests.shown(page)
            let directory = kind == .people || kind == .conversations
            #expect(page.note.isHidden == directory)
            #expect(page.emptyButton.isHidden == directory)
            if directory {
                #expect(page.emptyHint.stringValue.contains("name"))
                page.showAccountConnection(SearchAccountConnection(server: "example.org", summary: "Offline"))
                #expect(page.note.accessibilityLabel()?.contains("Offline") == true)
                page.showAccountConnection(nil)
            } else {
                #expect(page.emptyButton.title == "Load older messages")
            }
        }
    }

    /// Reconnect after a failed page and use either entry point without leaving a local search.
    @Test func earlierHistoryChecksOneChosenRoomAndCanRetryWithoutChangingTheQuery() async throws {
        let room = try RoomId("!prints:example.org")
        let missing = SearchIncompleteConversation(room: room, name: "Print plates", limit: .notDownloaded, canLoadHistory: true)
        let facts = SearchCoverageFacts(downloading: SearchShortHistory(oldest: nil, conversations: 1), incomplete: [missing])
        let page = try await Self.empty("zzqqxx", coverage: facts)
        var tried: [RoomId] = []
        page.loadHistory = {
            tried.append($0)
            return tried.count > 1
        }
        page.refresh()
        page.showAccountConnection(SearchAccountConnection(server: "example.org", summary: "Offline"))
        #expect(!page.emptyButton.isHidden && !page.emptyButton.isEnabled)
        page.showAccountConnection(nil)
        page.emptyButton.performClick(nil)
        await page.settled()
        #expect(page.note.accessibilityLabel()?.contains("Couldn’t load") == true)
        let choices = try #require(page.incompleteMenu().items.first { $0.title == missing.name }?.submenu)
        choices.performActionForItem(at: 0)
        await page.settled()
        #expect(tried == [room, room])
        #expect(page.model.text.text == "zzqqxx")
        #expect(page.note.accessibilityLabel()?.contains("Loaded more") == true)
    }

    /// Try Again searches the original terms after a failed search.
    @Test func aFailureSaysSoAndTryAgainSearchesAgain() async throws {
        let attempts = Atomic<Int>(0)
        let page = try Self.page { _ throws(SearchPageFailure) in
            if attempts.add(1, ordering: .relaxed).newValue == 1 {
                throw .unavailable
            }
        }
        page.model.search("pricing")
        await Self.until { if case .failed = page.model.state { true } else { false } }
        page.refresh()
        page.view.layoutSubtreeIfNeeded()
        let failed = (page.emptyTitle.stringValue, page.emptyTitle.font?.pointSize, page.emptyGlyph.isHidden, page.emptyButton.title, page.cards.count)

        page.emptyButton.performClick(nil)
        await Self.until { if case .shown = page.model.state { true } else { false } }
        page.refresh()

        #expect(failed.0 == L10n.searchPageQueryUnavailable(query: UserText("pricing")))
        #expect(failed.1 == 13)
        #expect(failed.2 == false)
        #expect(failed.3 == "Try Again")
        #expect(failed.4 == 0)
        #expect(!page.cards.isEmpty)
        #expect(page.emptyGlyph.isHidden)
    }

    /// The warning and its words fit in one group and the action clears a wrapped heading.
    @Test func anUnavailableSearchFitsTheEntireWarningInsideTheColumn() async throws {
        let page = try Self.page { _ throws(SearchPageFailure) in throw .unavailable }
        page.model.search("pricing")
        await Self.until { if case .failed = page.model.state { true } else { false } }
        page.view.frame.size.width = 1440
        page.refresh()
        page.view.layoutSubtreeIfNeeded()
        let wide = page.emptyTitle.frame
        let englishWidth = page.emptyTitle.unwrappedWidth

        page.view.frame.size.width = 196
        page.refresh()
        page.view.layoutSubtreeIfNeeded()
        let heading = page.emptyTitle.frame
        let mark = page.emptyGlyph.frame
        let action = page.emptyButton.frame

        #expect(wide.width >= englishWidth + 2 * page.emptyTitle.inkInset)
        #expect(heading.height > wide.height)
        #expect(mark.minX >= WorkspaceCollectionMetrics.inset)
        #expect(heading.maxX <= page.document.bounds.width - WorkspaceCollectionMetrics.inset)
        #expect(action.minY >= heading.maxY)
    }

    /// Mistake: a filter that names nobody shown as a bold title, with no way to the person meant, or the chosen match
    /// written somewhere else than the filter's own place in the text (S7).
    @Test func aFilterNamingNobodySaysSoAndOffersItsClosestMatches() async throws {
        let page = try Self.page()
        page.model.search("from:@sar pricing")
        await Self.until { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        page.view.layoutSubtreeIfNeeded()
        let sentence = (Self.plain(page.emptyTitle.stringValue), page.emptyTitle.font?.pointSize, page.candidates.isHidden, page.candidates.shown.string)

        page.candidates.follow(SearchResultsPageController.candidateLink(0))
        await Self.until { if case .shown(let shown) = page.model.state { shown.page.unresolved.isEmpty } else { false } }

        #expect(sentence.0 == "No person named “@sar”")
        #expect(sentence.1 == 15)
        #expect(sentence.2 == false)
        #expect(sentence.3.contains("Sara Chen"))
        #expect(page.model.text.text == "from:@sara:example.org pricing")
    }

    /// A page with exact mentions stays quiet. An older match on a later page adds the notice beneath the filters,
    /// and a new exact-only search removes it.
    @Test func theOlderMentionNoteFollowsTheShownPages() async throws {
        let calendar = Self.calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16)))
        let corpus = try SearchPageFixture.company(today: today, calendar: calendar)
        let source = OlderMentionPageSource(corpus: corpus)
        let model = SearchPageModel(source: source, today: { today }, calendar: calendar)
        let page = SearchResultsPageController(model: model)
        page.locale = Locale(identifier: "en_US")
        page.view.frame = CGRect(x: 0, y: 0, width: 900, height: 700)

        page.model.search("mentions:me")
        await page.model.settled()
        page.refresh()
        let exactIsQuiet = page.olderMentionNote.isHidden
        page.model.loadMore()
        await page.model.settled()
        page.refresh()
        page.view.layoutSubtreeIfNeeded()
        let visible = !page.olderMentionNote.isHidden
        let text = page.olderMentionNote.stringValue
        let filterBottom = page.chips.map(\.frame.maxY).max()
        let noteTop = page.olderMentionNote.frame.minY
        let sortTop = page.sortButton.frame.minY
        page.model.search("pricing")
        await page.model.settled()
        page.refresh()

        #expect(exactIsQuiet)
        #expect(visible)
        #expect(text == "Older results are matched by your name.")
        #expect(filterBottom.map { $0 <= noteTop && noteTop < sortTop } == true)
        #expect(page.olderMentionNote.isHidden)
    }

    // MARK: Support

    /// UTC.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// A page over the stand-in's company, its source running `before` ahead of each answer, laid out 900 by 700.
    static func page(
        clock: any InstantClock = TimeSourceInstantClock(.system),
        before: @escaping @Sendable (SearchPageRequest) async throws(SearchPageFailure) -> Void = { _ in }
    ) throws -> SearchResultsPageController {
        let calendar = calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let corpus = try SearchPageFixture.company(today: today, calendar: calendar, before: before)
        let model = SearchPageModel(source: corpus, today: { today }, calendar: calendar)
        let page = SearchResultsPageController(model: model, loadingClock: clock)
        page.locale = Locale(identifier: "en_US")
        page.view.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        return page
    }

    /// A page that searched `text` and found nothing, with `coverage`, shown and laid out.
    static func empty(_ text: String, coverage: SearchCoverageFacts = .complete) async throws -> SearchResultsPageController {
        let page = try page()
        page.model.coverage = coverage
        page.model.search(text)
        await until { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        page.view.layoutSubtreeIfNeeded()
        return page
    }

    /// `text` without the isolation marks the strings put around inserted values.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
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

/// Holds every answer until the test opens it.
final class AnswerGate: Sendable {
    /// Whether it is open, and the answers waiting.
    private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    /// Waits until the gate is open.
    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume = state.withLock { state in
                if state.open {
                    return true
                }
                state.waiting.append(continuation)
                return false
            }
            if resume {
                continuation.resume()
            }
        }
    }

    /// Opens the gate: every waiting answer goes on, and later ones pass at once.
    func open() {
        let waiting = state.withLock { state in
            state.open = true
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// Reuses sample search cards, with an exact first page and an older mention arriving on load-more.
private struct OlderMentionPageSource: SearchResultsSource {
    /// Supplies ordinary sample results and counts.
    let corpus: SearchPageFixture

    /// Returns sample results with a mention marker only on the next page of the filtered search.
    func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        let sample = try await corpus.page(SearchPageRequest(text: "pricing", kind: request.kind, sort: request.sort))
        guard request.text == "mentions:me" else {
            return sample
        }
        return SearchResultsPage(
            items: sample.items, next: request.cursor == nil ? SearchPageCursor("older-mention") : nil,
            olderMention: request.cursor != nil)
    }

    /// The test's sample counts.
    func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] {
        try await corpus.counts(SearchPageRequest(text: "pricing", kind: request.kind, sort: request.sort))
    }

    /// No spelling help.
    func corrections(of term: String) async -> [String] { [] }

    /// No extra facet values.
    func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async -> [SearchFacetValue] { [] }
}

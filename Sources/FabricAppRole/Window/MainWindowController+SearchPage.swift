internal import AppKit
package import Foundation
internal import FabricCore
internal import FabricE2EE
package import FabricPresentation
internal import FabricUI

/// The new results page (DESIGN.md 3.6.3 to 3.6.6), beside today's until the engine is plugged in: one switch,
/// `useSearchResultsPage(source:coverage:)`, puts it in the results card in place of today's results, for tests and
/// renders now and for the app once its source is the engine. Without it the window shows today's results unchanged.
extension MainWindowController {
    /// Shows the new results page over `source` in the results card from now on, the coverage note told `coverage`;
    /// `today` and `calendar` date its cards and "Last 7 Days" (the window's clock unless a corpus has its own). Its People
    /// kind also lists the people search finds for the account (`searchPeople(of:)`, the panel's one source: people
    /// this Mac knows and the homeserver's user directory), after `source`'s own.
    package func useSearchResultsPage(
        source: any SearchResultsSource, coverage: SearchCoverageFacts = .complete, today: (() -> Date)? = nil, calendar: Calendar = .autoupdatingCurrent
    ) {
        guard let search, let session else {
            return
        }
        let account = session.surface.key
        let echo = parts.echoClock
        let people = SearchPeopleResults(inner: source, people: searchPeople(of: session))
        let model = SearchPageModel(source: people, today: today ?? { TimeFormatter.date(of: echo.now()) }, calendar: calendar)
        model.coverage = coverage
        let surface = session.surface
        let own = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        // A result's message is read and drawn as its conversation shows it (the owner's report of 2026-11-18).
        model.itemReader = StoreSearchMessageItems(
            readers: surface.readers, own: own, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale))
        let page = SearchResultsPageController(model: model, avatars: session.avatars)
        let driver = searchField.driver
        page.conversationName = { [weak driver] value in driver?.conversation(value) }
        driver.conversationNamesChanged = { [weak page] in
            guard let page, page.isViewLoaded else {
                return
            }
            page.refresh()
        }
        page.clock = parts.clock
        page.locale = parts.locale
        page.poster = parts.poster
        page.screenReader = parts.screenReader
        page.messageRows = SearchPageRows(
            account: account, textLayout: textLayout, media: TimelineMediaInterest(source: mediaInterest), people: TimelinePeoplePhotos(source: peoplePhotos),
            locale: parts.locale)
        page.opensRegion = { [weak self] target, timeline in
            self?.pane.open(target, in: timeline)
        }
        model.textChanged = { [weak self] text in
            self?.searchField.show(text: text)
        }
        page.opened = { [weak self] result in
            self?.openSearchResult(Self.destination(of: result, account: account))
        }
        page.committed = { [weak self] result in
            self?.commitSearchResult(Self.destination(of: result, account: account))
        }
        page.escaped = { [weak self] in
            self?.searchField.clear()
            self?.escapeSearch()
        }
        search.page = page
        search.presenter.host.show(page)
    }

    /// ⌘G and ⇧⌘G (Edit > Find > Find Next, Find Previous): while the new results page is open they choose the next and
    /// the previous result from anywhere in the window (S20, O11), the composer and the transcript included, so the
    /// window answers them before a focused text view can take them; with the page closed they go to the menus as before.
    func stepSearchResults(_ event: NSEvent) -> KeyEquivalentAnswer {
        guard let search, search.isOpen, let page = search.page, event.type == .keyDown,
            event.charactersIgnoringModifiers?.lowercased() == "g"
        else {
            return .notHandled
        }
        switch event.modifierFlags.intersection([.command, .option, .control, .shift]) {
        case [.command]: page.step(1, wrapping: true)
        case [.command, .shift]: page.step(-1, wrapping: true)
        default: return .notHandled
        }
        return .handled
    }

    /// The step Find Next or Find Previous (Edit › Find, `sender`'s tag the text finder's action) takes through the results
    /// page while it is open in this window, whichever text has the focus (S20, O11, chosen with the mouse as ⌘G is);
    /// nil while the page is closed or for another finder action, which stay the focused text's.
    func findStep(of sender: Any?) -> Int? {
        guard let search, search.isOpen, search.page != nil, let item = sender as? any NSValidatedUserInterfaceItem else {
            return nil
        }
        switch NSTextFinder.Action(rawValue: item.tag) {
        case .nextMatch?: return 1
        case .previousMatch?: return -1
        default: return nil
        }
    }

    /// Where a message hit opens: its conversation at the event, in its thread for a reply.
    static func destination(of result: SearchMessageResult, account: AccountKey) -> Destination {
        .event(account, result.record.room, result.record.event, result.record.thread)
    }
}

extension WindowSearch {
    /// The words the chosen result's row keeps marked beside the results: the new page's matched words when it is
    /// shown, today's otherwise.
    func marks(of event: EventId) -> [String] {
        guard let page else {
            return results.marks(of: event)
        }
        guard let card = page.cards.first(where: { $0.result.record.event == event }) else {
            return []
        }
        let text = card.result.record.text as NSString
        return card.result.matches.compactMap { span in
            span.range.upperBound <= text.length ? text.substring(with: NSRange(location: span.range.lowerBound, length: span.range.count)) : nil
        }
    }
}

internal import AppKit
internal import FabricAPI
package import Foundation
internal import FabricCore
internal import FabricE2EE
package import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricUI

extension MainWindowController {
    /// Installs the results page over an injected source and clock, as used by test and render fixtures.
    package func useSearchResultsPage(
        source: any SearchResultsSource, coverage: SearchCoverageFacts = .complete, today: (() -> Date)? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        guard let search, let session else {
            return
        }
        let page = makeSearchResultsPage(for: session, source: source, coverage: coverage, today: today, calendar: calendar)
        search.presenter.host.show(page)
    }

    /// Composes one account's results page, through the same path for the search service and fixtures.
    func makeSearchResultsPage(
        for session: AccountSession, source: any SearchResultsSource, coverage: SearchCoverageFacts = .complete,
        today: (() -> Date)? = nil, calendar: Calendar = .autoupdatingCurrent
    ) -> SearchResultsPageController {
        let account = session.surface.key
        let echo = parts.echoClock
        let model = SearchPageModel(source: source, today: today ?? { TimeFormatter.date(of: echo.now()) }, calendar: calendar)
        model.coverage = coverage
        let surface = session.surface
        let own = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        // A result's message is read and drawn as its conversation shows it (the owner's report of 2026-11-18).
        model.itemReader = StoreSearchMessageItems(
            readers: surface.readers, own: own, formatter: TimeFormatter(calendar: calendar, locale: parts.locale))
        let page = SearchResultsPageController(model: model, avatars: session.avatars, displayOptions: parts.displayOptions)
        page.showAccountConnection(Self.searchConnection(for: session))
        page.undecryptableRemedies = timeline.undecryptableRemedies
        let driver = searchField.driver
        page.conversationName = { [weak driver] value in driver?.conversation(value) }
        page.roomList = { [weak session] in (session?.list.displayed ?? [], own.user) }
        page.document.selectQuery = { [weak self] in self?.searchField.replaceQuery() }
        driver.conversationNamesChanged = { [weak page] in
            guard let page, page.isViewLoaded else {
                return
            }
            page.refresh()
        }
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
            self?.search?.presenter.followLayout()
        }
        page.unresolvedChanged = { [weak self] query, filters in
            self?.searchField.showUnresolved(filters, in: query)
        }
        page.opened = { [weak self] result in
            self?.openSearchResult(Self.destination(of: result, account: account))
        }
        page.committed = { [weak self] result in
            self?.commitSearchResult(Self.destination(of: result, account: account))
        }
        page.openedReplies = { [weak self] result in
            let root = result.record.event
            self?.commitSearchResult(.event(account, result.record.room, root, .thread(root: root)))
        }
        page.forwarded = { [weak self, weak page] result in
            let event = result.record.event
            self?.forwardEvent(event, in: TimelineKey(account: account, room: result.record.room, thread: .main), showing: page?.model.item(of: event))
        }
        page.savedFile = { [weak self] media, result in
            self?.saveMedia(media, in: TimelineKey(account: account, room: result.record.room, thread: .main))
        }
        page.openedFile = { [weak self] media, room in
            self?.openMedia(media, in: TimelineKey(account: account, room: room, thread: .main))
        }
        page.openedPictures = { [weak self] sequence in
            self?.openSearchPictures(sequence)
        }
        page.openedFileMessage = { [weak self] hit in
            guard self?.session?.surface.key == account else { return }
            self?.commitSearchResult(.event(account, hit.room, hit.event, hit.thread))
        }
        page.openedProfile = { [weak self, weak page, weak session] person in
            guard let self, let session, self.session === session, search?.page === page, session.drawsInWindow else { return }
            parts.recording.record(.navigated(.profile(account, person.user)))
            openDirectoryProfile(person, in: session)
        }
        page.openedSpace = { [weak self] space in
            guard self?.session?.surface.key == account else { return }
            self?.presentSpaceExplorer(of: space.room, titled: SearchWords.conversationName(space))
        }
        page.copiedLink = { [weak self] result in
            self?.pane.copyLink(to: result.record.event, in: result.record.room)
        }
        page.openedConversation = { [weak self] room in
            guard self?.session?.surface.key == account else { return }
            self?.commitSearchResult(.room(account, .room(room), via: []))
        }
        page.loadHistory = { [weak self, weak session, weak page] room in
            guard let session, let page, self?.session === session, self?.search?.page === page else { return false }
            // The menu can outlive membership. Only ever ask for a page of the chosen
            // joined room. The query itself stays on this Mac.
            let membership = try? await session.surface.readers.read { snapshot throws(StoreFailure) in
                try RoomFacts(account: own.user).ownMembership(of: room, in: snapshot)
            }.value
            guard case .known(.joined) = membership, self?.session === session, self?.search?.page === page,
                session.drawsInWindow, !Task.isCancelled else { return false }
            guard case .paged(let report) = await session.surface.pagination.paginate(.historyFetch(room)) else { return false }
            switch report.stop {
            case .discardedStale, .unavailable, .noProgress: return false
            default: return true
            }
        }
        page.escaped = { [weak self, weak page] in
            guard let self else { return }
            if let user = page?.selectedPerson, details.panelPerson?.user == user, details.panel != nil {
                closeRightCard()
                if let page, search?.page === page { window?.makeFirstResponder(page.document) }
            } else {
                searchField.escape()
            }
        }
        page.chooseDateRange = { [weak self, weak session] initial, chosen in
            guard let self, let session else {
                return
            }
            let latest = model.today()
            session.ui.chooseDateRange(initial: initial, latest: latest, calendar: calendar, on: window) { answer in
                if case .chosen(let days) = answer {
                    chosen(days)
                }
            }
        }
        if let window = window as? ShellWindow {
            page.installShortcuts(in: window.shortcuts) { [weak self, weak page] in
                self?.search?.isOpen == true && self?.search?.page === page
            }
        }
        return page
    }

    /// Follows the same current-account status while full-width results cover the sidebar.
    func refreshSearchConnection(for session: AccountSession) {
        guard self.session === session else { return }
        search?.page.showAccountConnection(Self.searchConnection(for: session))
    }

    /// Uses the ordinary account wording if this query already has complete server coverage.
    private static func searchConnection(for session: AccountSession) -> SearchAccountConnection? {
        let wording = HealthWording(user: session.surface.account.userId)
        if session.health.isOffline || session.listModel.standing == .noPath {
            return SearchAccountConnection(server: wording.server, summary: HealthLine.offline.text)
        }
        if session.listModel.standing == .serverUnreachable {
            return SearchAccountConnection(server: wording.server, summary: HealthLine.serverUnreachable(wording).text)
        }
        return nil
    }

    /// Routes the search menu, its aliases and the open-results keys in their own contexts.
    func installSearchShortcuts(in dispatcher: ShortcutDispatcher) {
        searchField.installShortcuts(in: dispatcher)
        dispatcher.register(
            SearchCallFileShortcuts.search, isInScope: { [weak self] in self?.search?.isOpen != true },
            isEnabled: { [weak self] in self?.canPerform(.search) == true },
            perform: { [weak self] in self?.perform(.search) })
        dispatcher.register(
            SearchCallFileShortcuts.findInConversation, isEnabled: { [weak self] in self?.canPerform(.findInConversation) == true },
            perform: { [weak self] in self?.perform(.findInConversation) })
        let steps = [(SearchCallFileShortcuts.findNext, 1), (SearchCallFileShortcuts.findPrevious, -1)]
        for (command, step) in steps {
            dispatcher.register(
                command, isInScope: { [weak self] in self?.search?.isOpen == true },
                isEnabled: { [weak self] in self?.lockedSlots.state == .active },
                perform: { [weak self] in self?.stepSearch(step) })
        }
    }

    /// Find moves within search, even if the user was composing beside the results.
    /// Leave the arrows and Return with the list. An empty page can still take a new query.
    func stepSearch(_ step: Int) {
        guard let search, search.isOpen, let window, lockedSlots.state == .active else { return }
        guard search.page.canEnterResults else {
            searchField.replaceQuery()
            return
        }
        window.makeFirstResponder(search.page.document)
        search.page.step(step, wrapping: true)
    }

    /// The step Find Next or Find Previous (Edit › Find, `sender`'s tag the text finder's action) takes through the results
    /// page while it is open in this window, whichever text has the focus (S20, O11, chosen with the mouse as ⌘G is);
    /// nil while the page is closed or for another finder action, which stay the focused text's.
    func findStep(of sender: Any?) -> Int? {
        guard let search, search.isOpen, let item = sender as? any NSValidatedUserInterfaceItem else {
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
    /// The words the selected result keeps marked in the conversation preview.
    func marks(of event: EventId) -> [String] {
        page.markedWords(for: event)
    }
}

package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricPlatform
package import FabricPresentation
package import FabricRuntime
package import FabricTextLayout
package import FabricSearch
internal import FabricStrings
internal import SwiftUI

/// The results page (DESIGN.md 3.6.3 to 3.6.6, C64; spec S11 to S19), Slack's current search window (`search/022`):
/// "Results for: <query>", one category menu followed by available filters, the sort and count lines, the coverage
/// note, a correction, then the results.
///
/// Every filter the row sets is written into the query's text through `SearchPageModel`, which tells the field
/// (Q9, S14). A click or an arrow chooses a card and `opened` shows its message beside the results; Return or a double
/// click hands it to `committed`; Escape to `escaped`. The scroll position is the page's own, so Back finds it as it
/// was. Nothing on the page acts on the click that only brings Fabric forward.
///
/// ```swift
/// let page = SearchResultsPageController(model: SearchPageModel(source: source, today: { clock.now }))
/// page.opened = { result in window.showBeside(result.record.event) }
/// page.model.search("pricing")
/// ```
package final class SearchResultsPageController: ProgrammaticViewController {
    /// The page's state.
    package let model: SearchPageModel
    /// The account's connection notice while this page covers the sidebar.
    private var accountConnection: SearchAccountConnection?
    /// Shows a chosen message beside the results (S18).
    package var opened: (SearchMessageResult) -> Void = { _ in }
    /// Makes a message the window's conversation (Return, a double click).
    package var committed: (SearchMessageResult) -> Void = { _ in }
    package var openedReplies: (SearchMessageResult) -> Void = { _ in }
    /// Escape on the page.
    package var escaped: () -> Void = {}
    /// Forwards a result's message (its hover action).
    package var forwarded: (SearchMessageResult) -> Void = { _ in }
    /// Copies a link to a result's message (its hover menu).
    package var copiedLink: (SearchMessageResult) -> Void = { _ in }
    /// Saves a result's file (its file card's Download).
    package var savedFile: (MediaItem, SearchMessageResult) -> Void = { _, _ in }
    /// Opens a result's file in the viewer (its file card's File details).
    package var openedFile: (MediaItem, RoomId) -> Void = { _, _ in }
    package var openedPictures: (MediaViewerSequence) -> Void = { _ in }
    package var openedFileMessage: (SearchFileHit) -> Void = { _ in }
    package var openedProfile: (SearchPerson) -> Void = { _ in }
    package var openedSpace: (SearchConversation) -> Void = { _ in }
    /// The result whose hover menu is open.
    private var menuResult: SearchMessageResult?
    /// The submitted query and the clauses the resolver could not identify.
    package var unresolvedChanged: (String, [SearchUnresolvedFilter]) -> Void = { _, _ in }
    /// Opens a conversation chosen in the menu of Show Conversations.
    package var openedConversation: (RoomId) -> Void = { _ in }
    /// An explicit request for the next page of a single conversation's history.
    package var loadHistory: ((RoomId) async -> Bool)?
    private enum HistoryStatus { case loading, loaded, failed }
    private var historyRequest: (room: RoomId, status: HistoryStatus)?
    /// Asks the window's sheet for the first and the last day to search, starting on the days given, and hands on the
    /// days chosen (Date › Custom Range…, C-197); nil where no sheet can ask, and then More offers no Custom Range….
    package var chooseDateRange: ((_ initial: ClosedRange<Date>, _ chosen: @escaping @MainActor (ClosedRange<Date>) -> Void) -> Void)?
    /// Pops a menu up in a view, its top-leading corner at a point of the view, in place of the page's menu card (tests).
    package var popsMenu: ((NSMenu, NSView, CGPoint) -> Void)?
    /// Told each time a pass of the cards' text layout ended and the page was laid out again (tests count them).
    package var textLaidOut: () -> Void = {}
    /// What the cards draw each message with, as its conversation does (the window's text layout, media and the
    /// people's pictures); none draws each card from its record alone.
    package var messageRows: SearchPageRows? {
        didSet {
            followPhotos()
            followFileTiles()
        }
    }
    /// A picture that arrives grows its card's row from the waiting tile, as a person's photo does.
    private func followFileTiles() {
        if let media = messageRows?.media {
            media.onTile = { [weak self] _, _ in self?.relayout() }
        }
    }
    /// Opens a link or pill of a result's message, in its conversation, as the transcript does.
    package var opensRegion: (RegionTarget, TimelineKey) -> Void = { _, _ in }
    /// Where the result count is announced (DESIGN.md 3.6.8.6); none announces nothing.
    package var poster: (any AccessibilityPosting)?
    /// Whether VoiceOver runs, read before each announcement.
    package var screenReader: (any ScreenReaderStatus)?
    /// The search whose count was announced last: each search, kind and order is announced once, a next page never.
    private var announcedRequest: SearchPageRequest?
    /// The handlers of the cards' rows, held here: a row holds its handler weakly.
    private var rowHandlers: [EventId: SearchPageRowHandler] = [:]
    /// The fully prepared excerpts, by the layout key of their messages.
    private var foldedTexts: [LayoutKey: PreparedText] = [:]
    /// Whether the cards' text is being measured and prepared.
    private var textLayoutRunning = false
    /// The cards' width laid out last.
    private var cardWidth: CGFloat = 0
    /// The locale numbers and dates are written in.
    package var locale = Locale.autoupdatingCurrent
    /// The scroll view.
    package let scroll = ListScrollView()
    /// The cards' hover: the one card under the pointer draws `rowHover` (B-125), decided from where the pointer is on
    /// every move, scroll and layout, none under the facet popover or another view over the page.
    package let hover = HoverTracker<EventId>()
    /// The page's content.
    package let document = SearchPageDocumentView()
    /// The title.
    package let titleLabel = searchLabel(FabricFont.font(size: 18, weight: .regular, design: .standard))
    /// The sidebar's identity of a conversation filter, including the mark and avatar.
    package var conversationName: (String) -> SearchConversation? = { _ in nil }
    package var roomList: () -> ([RoomListItem], UserId?) = { ([], nil) }
    /// The current result kind and the menu of counts for all kinds.
    package let categoryPicker = SearchCategoryPicker(accessibilityName: L10n.searchPageKindSpoken())
    /// The filter row's chips, in order.
    package private(set) var chips: [SearchFilterChip] = []
    /// The divider after In.
    package let divider = SearchFilterDivider()
    /// Clear Filters.
    package let clearFilters = SearchPageLink()
    /// The sort's name and chevron, a pop-up button over the sorts.
    package let sortButton = SearchPageLink()
    /// The count line.
    package let countLine = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
    /// The spinner before "Searching…".
    let spinner = SearchArcSpinner()
    /// The coverage note's shield.
    let noteGlyph = DecorativeImageView()
    /// The note beneath the filters when an older result matched by name.
    package let olderMentionNote = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard))
    /// The coverage note.
    package let note = SearchLinkTextView()
    /// What the account can do to bring the keys of messages this Mac cannot read, which the coverage menu offers as the
    /// transcript's unreadable rows do (C-433); the window keeps it current.
    package var undecryptableRemedies = UndecryptableRemedies.unknown
    /// The correction line.
    package let correction = SearchLinkTextView()
    /// Runs the original query or the optional suggestion, according to the current results.
    package let correctionAction = ContentLinkButton(title: "", font: FabricFont.font(size: 13.5, weight: .regular, design: .standard), takesFirstClick: false)
    /// The message cards shown, by event.
    package private(set) var cards: [SearchPageCardView] = []
    /// The request whose result views are mounted.
    private var displayedRequest: SearchPageRequest?
    /// One grace period per read. A nil timer means the placeholders are due.
    private var loading: (request: SearchPageRequest, timer: ModelTask?)?
    private let loadingClock: any InstantClock
    /// Whether the draft in the toolbar was rejected because its date cannot be read.
    private var unreadableDateDraft = false
    /// The rows of the other kinds.
    private(set) var rows: [NSView] = []
    /// Files and directory results have no message preview. Keep the selected
    /// identity across a refresh but never the position of a disappeared row.
    private var rowItems: [SearchResultItem] = []
    private var rowLabels: [RoomId: RoomListItem.AddressLabel] = [:]
    private var rowQuery = ""
    private var selectedRow: SearchPageRow.Key?
    package var selectedPerson: UserId? {
        if case .person(let person) = selectedRow { return person }
        return nil
    }
    private var selectedIndex: Int? {
        guard let selectedRow else { return nil }
        return rowItems.firstIndex { SearchPageRow.key($0) == selectedRow }
    }
    /// The Files kind's rows with the event that carries each file, in the page's order: their leads show the file's
    /// picture as its conversation has it (C-62).
    package private(set) var fileRows: [(event: EventId, row: SearchPageFileCard)] = []
    /// The skeleton cards while loading.
    package private(set) var skeletons: [SkeletonPlaceholderRow] = []
    /// The quiet line after the last result when only the newest matches were ranked.
    package let rankedLine = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard), lines: 2)
    /// The empty state's title and sentence, the error's sentence.
    package let emptyTitle = SetupFormLabel(text: "", font: FabricFont.font(.emptyTitle), ink: FabricColor.color(.nameText), lines: 1)
    /// The empty state's sentence.
    package let emptyHint = ContentStateView.makeLabel(.init(), lines: 3)
    /// The outline `exclamationmark.triangle` before the error's sentence.
    package let emptyGlyph = DecorativeImageView()
    /// An unresolved filter's closest matches, each a link that writes it in the filter's place (S7).
    package let candidates = SearchLinkTextView()
    /// The unresolved filter shown, whose candidates the links name.
    private var unresolvedShown: SearchUnresolvedFilter?
    /// Clear Filters under an empty result, or Try Again under the error.
    package let emptyButton = SearchOutlinedButton(style: .smallOutlined)
    /// The chosen card's event.
    package private(set) var chosen: EventId?
    /// Arrows and Return follow the choice immediately. The accent confirms the preview.
    package var openingPreview: EventId? {
        didSet {
            if let oldValue { built[oldValue]?.opening = false }
            if let openingPreview { built[openingPreview]?.opening = true }
        }
    }
    private var pendingStep: (request: SearchPageRequest, index: Int, wrap: Bool, focus: ObjectIdentifier, commit: Bool)?
    /// The From or In popover, while open.
    package private(set) var popover: SearchFacetPopover?
    /// The live control that opened the facet and receives focus after Escape.
    private weak var facetOpener: NSView?
    /// Only the last requested text can populate the open picker.
    private var facetLookupSequence: UInt64 = 0
    /// The page's own tasks.
    private let tasks = ModelTasks()
    /// The scroll's observation, which asks for the next page near the end.
    private var scrollObservation: NotificationObservation?
    /// Whether the model changed since the page last showed it: the next layout shows it.
    private var isStale = false
    /// The cards built, by event, kept while their results are listed so Show More stays.
    private var built: [EventId: SearchPageCardView] = [:]
    /// Repaint matches in an adjacent transcript only when the result cards change.
    package var matchesChanged: () -> Void = {}

    package func markedWords(for event: EventId, in room: RoomId? = nil) -> [String] {
        guard let result = built[event]?.result, room == nil || result.record.room == room else { return [] }
        return Self.markedWords(of: result)
    }
    /// This page's account, used for faces while a result draws from its record alone.
    private weak var avatars: (any RoomAvatarImages)?
    /// The display contrast for the filter controls.
    private let displayOptions: DisplayOptionsSource
    /// Redraws mounted controls when the display contrast changes.
    private var displayRegistration: DisplayOptionsRegistration?
    /// Photos of the current query's conversation filters.
    private let conversationPhotos = SearchConversationBadgePhotos()

    /// A page over `model`.
    package init(
        model: SearchPageModel, avatars: (any RoomAvatarImages)? = nil, displayOptions: DisplayOptionsSource = .shared,
        loadingClock: any InstantClock = TimeSourceInstantClock(.system)
    ) {
        self.model = model
        self.loadingClock = loadingClock
        self.avatars = avatars
        self.displayOptions = displayOptions
        super.init()
        conversationPhotos.changed = { [weak self] in self?.refreshConversationBadges() }
        displayRegistration = displayOptions.observe { [weak self] options in
            guard let self else { return }
            for chip in chips {
                chip.contrast = options.contrast
            }
            updateSpinnerMotion()
        }
    }

    private func updateSpinnerMotion() {
        let turns = displayOptions.options.motion == .standard
        spinner.animates = turns && !spinner.isHidden
    }

    /// Releases the display observation with the page.
    isolated deinit {
        loading?.timer?.cancel()
        displayRegistration?.cancel()
    }

    /// The scroll view holding the page.
    override package func loadView() {
        scroll.drawsBackground = false
        SlackScroller.install(in: scroll)
        document.identifier = SearchIdentifier.resultsCard
        document.setAccessibilityElement(true)
        document.setAccessibilityRole(.group)
        document.setAccessibilityLabel(L10n.searchResultsLabel())
        document.setAccessibilityIdentifier(SearchIdentifier.resultsCard.rawValue)
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.scrolled()
        }
        hover.element = { [weak self] point in self?.hoveredCard(at: point) }
        hover.nearActions = { [weak self] event, point in self?.built[event]?.nearActions(at: point) == true }
        hover.offerActions = { [weak self] event in self?.built[event]?.offerActions() }
        scroll.onWheel = { [weak hover] in hover?.pauseUntilPointerMoves() }
        hover.changed = { [weak self] previous, event in
            guard let self else { return }
            if let previous { built[previous]?.hovered = false }
            if let event { built[event]?.hovered = true }
        }
        document.page = self
        titleLabel.textColor = FabricColor.color(.bodyText)
        titleLabel.setVoiceOverHeading()
        sortButton.target = self
        sortButton.action = #selector(sortPressed(_:))
        sortButton.setVoiceOverRole(.popUpButton)
        sortButton.spokenName = L10n.searchPageSortedBy()
        clearFilters.show(L10n.searchPageClearFilters(), size: 13, chevron: false)
        clearFilters.target = self
        clearFilters.action = #selector(clearPressed(_:))
        countLine.textColor = FabricColor.color(.searchSecondaryText)
        olderMentionNote.textColor = FabricColor.color(.metaText)
        olderMentionNote.stringValue = L10n.searchPageOlderMention()
        olderMentionNote.isHidden = true
        noteGlyph.image = FabricSymbol.image(SymbolUse(.checkmarkShield, 13))
        noteGlyph.contentTintColor = FabricColor.color(.searchSecondaryText)
        note.followed = { [weak self] link in self?.followNote(link) }
        correction.setVoiceOverElement(true)
        correction.setAccessibilityRole(.staticText)
        correctionAction.target = self
        correctionAction.action = #selector(correctionPressed(_:))
        emptyTitle.textColor = FabricColor.color(.nameText)
        emptyTitle.alignment = .center
        emptyButton.target = self
        emptyButton.action = #selector(emptyButtonPressed(_:))
        emptyGlyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13))
        emptyGlyph.contentTintColor = FabricColor.color(.metaText)
        candidates.followed = { [weak self] link in self?.followCandidate(link) }
        rankedLine.textColor = FabricColor.color(.metaText)
        for view in [
            rankedLine, titleLabel, categoryPicker, divider, clearFilters, sortButton, spinner, countLine,
            olderMentionNote, noteGlyph, note, correction, correctionAction, emptyTitle, emptyHint, emptyButton,
            emptyGlyph, candidates,
        ] as [NSView] {
            document.addSubview(view)
        }
        categoryPicker.chipLook = SearchCategoryChipLook(
            face: SearchFilterChip.kindFace, height: SearchPageMetrics.chipHeight,
            colours: { native in
                let appearance = DesignAppearance(native)
                return SearchCategoryChipColours(
                    ink: FabricColor.resolved(.searchControlText, in: appearance).color, fill: FabricColor.resolved(.cardBackground, in: appearance).color,
                    edge: FabricColor.resolved(.searchCardEdge, in: appearance).color)
            },
            chevron: { ink in SlackGlyphTint.image(.caretDownChip, side: SearchPageMetrics.chipTrailingSide, ink: ink) })
        categoryPicker.chosen = { [weak self] index in
            guard let self, SearchResultKind.allCases.indices.contains(index) else { return }
            closePopover()
            model.choose(SearchResultKind.allCases[index])
        }
        view = scroll
        follow()
    }

    /// Shows what changed in the model, then lays the page out at the scroll view's width.
    override package func viewDidLayout() {
        super.viewDidLayout()
        followIfStale()
        relayout()
        hover.install(on: scroll)
    }

    /// Reacquires the query's photos when a previously hidden results page is shown again.
    override package func viewWillAppear() {
        super.viewWillAppear()
        refreshConversationBadges()
    }

    /// The title and In chip only need photos while the results page is present.
    override package func viewDidDisappear() {
        super.viewDidDisappear()
        conversationPhotos.clear()
    }

    private struct ReadingPosition {
        let event: EventId
        let offset: CGFloat
    }

    private var readingPosition: ReadingPosition? {
        let visible = scroll.contentView.documentVisibleRect
        guard let chosen, let card = built[chosen], visible.intersects(card.frame) else { return nil }
        return ReadingPosition(event: chosen, offset: card.frame.minY - visible.minY)
    }

    /// Holds the visible portion of the chosen message through text measurement and changes to the result order.
    private func relayout(keeping previous: ReadingPosition? = nil) {
        let position = previous ?? readingPosition
        document.layoutPage(width: scroll.contentSize.width, visibleHeight: scroll.contentSize.height, paneWidth: scroll.frame.width)
        if let position, let card = built[position.event] {
            // At the top keep the title and filters in view while the first
            // cards wrap beside a preview. A reader farther down keeps the hit.
            let atTop = scrollOffset.y <= 0 && card.frame.maxY <= scroll.contentSize.height
            let y = atTop ? 0 : card.frame.minY - position.offset
            if abs(y - scrollOffset.y) > 0.5 { scrollOffset = CGPoint(x: scrollOffset.x, y: y) }
        }
        positionFacet()
        startTextLayout()
        hover.recompute()
    }

    /// The card under `point` (window coordinates), when the window's hit there lands in the page and not on a view over
    /// it.
    private func hoveredCard(at point: CGPoint) -> EventId? {
        switch scroll.windowHit(at: point) {
        case .view(let hit):
            guard hit.isDescendant(of: scroll) else {
                return nil
            }
        case .nothing:
            return nil
        case .outsideWindow:
            break
        }
        let local = document.convert(point, from: nil)
        return cards.first { !$0.isHidden && $0.frame.contains(local) }?.result.record.event
    }

    // MARK: Following the model

    /// A new search after closing the card is different from replacing an answer still
    /// on screen. Release the parked rows before AppKit attaches and lays them all out.
    /// Back and Forward reopen the parked page directly without starting a search.
    package func startSearch(_ text: String, showing kind: SearchResultKind?, opening: Bool) {
        if historyRequest?.status != .loading { historyRequest = nil }
        select(nil)
        showUnreadableDateDraft(false)
        if opening { displayedRequest = nil }
        model.search(text, showing: kind)
        if opening, isViewLoaded { followIfStale() }
    }

    /// Back and Forward restore the page immediately. Keep the filters and any
    /// results in place, but don't show a negative answer until the index confirms it.
    package func refreshOnReturn() {
        guard model.needsIndexRefresh else { return }
        let checkingEmpty = !emptyTitle.isHidden && unresolvedShown == nil
        if checkingEmpty {
            emptyTitle.isHidden = true
            emptyHint.isHidden = true
            emptyButton.isHidden = true
            countLine.stringValue = L10n.searchPageSearching()
        }
        tasks.spawn { [weak self, model] in
            await model.refreshIfReady()
            if checkingEmpty { self?.refresh() }
        }
    }

    /// Shows the model's state now, and marks the page for the next layout whenever it changes (the model changes on
    /// the main actor, before its new value is stored, so the page reads it in that layout).
    private func follow() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.isStale = true
                self?.viewIfLoaded?.needsLayout = true
                self?.tasks.spawn { [weak self] in
                    self?.followIfStale()
                }
            }
        }
    }

    /// Shows the model again if it changed since the page last showed it (the next turn, or the next layout).
    private func followIfStale() {
        guard isStale else {
            return
        }
        isStale = false
        follow()
    }

    /// Shows the account's current connection state without replacing hits, selection or the request.
    package func showAccountConnection(_ connection: SearchAccountConnection?) {
        guard accountConnection != connection else { return }
        accountConnection = connection
        guard isViewLoaded else { return }
        refreshNote(state: model.state)
        if directHistory != nil, case .shown = model.state { emptyButton.isEnabled = canLoadHistory }
        view.needsLayout = true
    }

    /// Identifies the committed results while the person edits a rejected draft.
    package func showUnreadableDateDraft(_ unreadable: Bool) {
        guard unreadableDateDraft != unreadable else { return }
        unreadableDateDraft = unreadable
        if isViewLoaded { refreshConversationBadges() }
    }

    /// Keep a previous answer together across a quick lookup. A fresh search
    /// shows the controls and Searching immediately, without flashing fake rows.
    private func waitingForReplacement(_ state: SearchPageState) -> Bool {
        guard case .loading(let request, _) = state, displayedRequest != request, !keepsVisibleResults(during: request)
        else {
            loading?.timer?.cancel()
            loading = nil
            return false
        }
        if loading?.request != request {
            loading?.timer?.cancel()
            let deadline = loadingClock.now().advanced(by: MotionToken.loadingDelay.duration)
            let timer = tasks.spawnCancellable { [weak self, loadingClock] in
                try? await loadingClock.sleep(until: deadline)
                guard !Task.isCancelled, let self, self.loading?.request == request,
                    case .loading(let pending, _) = self.model.state, pending == request else { return }
                self.loading?.timer = nil
                self.refresh()
            }
            loading = (request, timer)
        }
        guard let before = displayedRequest, before.kind == request.kind, before.text != request.text else { return false }
        return loading?.timer != nil && (!cards.isEmpty || !rows.isEmpty)
    }

    /// Shows what the model holds.
    package func refresh() {
        let text = model.text
        let state = model.state
        guard !waitingForReplacement(state) else { return }
        let kind = model.kind
        showCategories(state, selected: kind)
        buildChips(text: text, kind: kind, names: model.names)
        // A menu only while the engine answering honours more than one order (the owner's report of 2026-11-18).
        let offered = model.sorts
        sortButton.show(SearchPageWords.sort(model.sort), size: 13, chevron: offered.count > 1)
        sortButton.isEnabled = offered.count > 1
        sortButton.setVoiceOverValue(SearchPageWords.sort(model.sort))
        let showsSort = kind == .messages || kind == .files
        sortButton.isHidden = !showsSort
        switch state {
        case .loading, .idle:
            unresolvedChanged(text.text, [])
            countLine.stringValue = L10n.searchPageSearching()
            spinner.isHidden = false
        case .shown(let shown):
            unresolvedChanged(shown.request.text, shown.page.unresolved)
            countLine.stringValue = SearchPageWords.count(shown.resultCount, locale: locale)
            spinner.isHidden = true
            announceCount(of: shown)
        case .failed:
            unresolvedChanged(text.text, [])
            countLine.stringValue = ""
            spinner.isHidden = true
        }
        if case .shown(let shown) = state {
            olderMentionNote.isHidden = !shown.olderMention
        } else {
            olderMentionNote.isHidden = true
        }
        refreshNote(state: state)
        updateSpinnerMotion()
        refreshCorrection(state: state)
        let previousRequest = displayedRequest
        let position = readingPosition
        refreshList(state: state, kind: kind)
        refreshConversationBadges()
        followItems(model.items)
        relayout(keeping: previousRequest == displayedRequest ? position : nil)
        // A callback queued by a loading frame can see an answer before its cards
        // are mounted. Consume navigation only from the frame that built them.
        if pendingStep != nil {
            switch state {
            case .loading: break
            case .shown(let shown):
                let request = shown.request
                tasks.onNextTurn { [weak self] in self?.applyPendingStep(for: request) }
            case .idle, .failed: cancelPendingStep()
            }
        }
    }

    /// Redraws the title and its In chip from the current query, including when a picture arrives.
    private func refreshConversationBadges() {
        let text = model.text
        let committed = displayedRequest?.text ?? text.text
        let previous = displayedRequest != nil && (unreadableDateDraft || committed != text.text)
        let subject = SearchFilterText(committed).clearingFilters().text
        conversationPhotos.follow(SearchConversationQuery(text.text, conversation: conversationName, inlineIcons: true).badges, from: avatars)
        let title = subject.isEmpty
            ? NSAttributedString(string: "Search Results", attributes: [.font: FabricFont.font(.headerTitle), .foregroundColor: FabricColor.color(.nameText)])
            : Self.title(subject, previous: previous)
        titleLabel.attributedStringValue = title
        titleLabel.setVoiceOverLabel(title.string)
        let places = text.values(of: .in)
        let place = places.count == 1 ? places.first.flatMap(conversationName) : nil
        chips.first { $0.role == .in }?.showConversation(place, photo: conversationPhotos.image(for: place?.photo))
    }

    /// The query carries the same title emphasis as the name in a conversation header.
    static func title(_ query: String, previous: Bool = false) -> NSAttributedString {
        let words = previous ? L10n.searchResultsPreviousTitle(query: UserText(query)) : L10n.searchResultsTitle(query: UserText(query))
        let result = NSMutableAttributedString(
            string: words, attributes: [.font: FabricFont.font(size: 18, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.bodyText)])
        let range = (words as NSString).range(of: query, options: .backwards)
        if range.location != NSNotFound {
            result.addAttribute(.font, value: FabricFont.font(.headerTitle), range: range)
        }
        return result
    }

    /// Shows the selected category and updates each menu item's count for the current query.
    private func showCategories(_ state: SearchPageState, selected: SearchResultKind) {
        let counts: [SearchResultKind: SearchCount] =
            switch state {
            case .shown(let shown): shown.counts.merging([shown.request.kind: shown.resultCount]) { _, selected in selected }
            case .loading(_, let known): known
            case .idle, .failed: [:]
            }
        let kinds = SearchResultKind.allCases
        guard let index = kinds.firstIndex(of: selected) else { return }
        let choices = kinds.map { kind in
            SearchCategoryChoice(
                name: SearchPageWords.kind(kind), menuTitle: SearchPageWords.category(kind, count: counts[kind], locale: locale))
        }
        let symbol = FabricSymbol.image(SymbolUse(Self.symbol(of: selected), SearchPageMetrics.kindChip.symbol))
        categoryPicker.show(choices, selected: index, symbol: symbol)
    }

    /// The available chips of the selected kind for the current query.
    private func buildChips(text: SearchFilterText, kind: SearchResultKind, names: [String: String]) {
        var wanted: [(SearchChipRole, SymbolName, String, Bool, String)] = []
        let places = text.values(of: .in)
        let place = places.count == 1 ? conversationName(places[0]) : nil
        // The kinds remain visible even when the answering engine honours no filters.
        let honoured = model.filters
        let filtering = (kind == .messages || kind == .files) && (!honoured.toggles.isEmpty || !honoured.facets.isEmpty)
        if filtering {
            if honoured.facets.contains(.people) {
                let from = text.values(of: .from)
                wanted.append((.from, .personFill, SearchPageWords.from(from.map { names[$0] ?? $0 }), !from.isEmpty, L10n.searchPageFrom()))
            }
            if honoured.facets.contains(.conversations) {
                let names = places.map { value in
                    conversationName(value).map { SearchWords.conversationName($0) }
                        ?? (value.hasPrefix("!") ? L10n.searchUnnamedConversation() : names[value] ?? value)
                }
                let mark: SymbolName = place?.mark == .privateRoom ? .lock : places.contains(where: { $0.hasPrefix("!") }) && place == nil ? .bubbleLeft : .number
                let scope = place.map(SearchWords.scope) ?? SearchPageWords.in(names)
                wanted.append((.in, mark, scope, !places.isEmpty, L10n.searchPageIn()))
            }
            for toggle in SearchQuickToggle.allCases where honoured.toggles.contains(toggle) {
                let words = SearchPageWords.toggle(toggle)
                wanted.append((.toggle(toggle), Self.symbol(of: toggle), words, model.isOn(toggle), words))
            }
            if !honoured.toggles.isEmpty {
                wanted.append((.more, .line3HorizontalDecrease, L10n.searchPageMore(), false, L10n.searchPageMore()))
            }
            for (modifier, words) in chosenThroughMore(text) {
                wanted.append((.chosen(modifier), Self.symbol(of: modifier), words, true, words))
            }
        }
        if chips.map(\.role) != wanted.map(\.0) {
            chips.forEach { $0.removeFromSuperview() }
            chips = wanted.map { role, symbol, words, chosen, spoken in
                let chip = SearchFilterChip(role: role, symbol: symbol, words: words, chosen: chosen, spokenName: spoken)
                chip.contrast = displayOptions.options.contrast
                chip.target = self
                chip.action = #selector(chipPressed(_:))
                addContent(chip)
                return chip
            }
        } else {
            for (chip, want) in zip(chips, wanted) {
                chip.show(words: want.2, chosen: want.3, symbol: want.1)
            }
        }
        clearFilters.isHidden = !text.hasFilters
    }

    /// The filters written in `text` that have no chip of their own, each with its words: they follow More (S13).
    private func chosenThroughMore(_ text: SearchFilterText) -> [(SearchModifier, String)] {
        let lastSeven = SearchPageModel.lastSevenDays(from: model.now, calendar: model.calendar)
        var chosen: [(SearchModifier, String)] = []
        for clause in text.clauses {
            guard case .filter(let modifier, let value) = clause.kind else {
                continue
            }
            switch (modifier, value) {
            case (.from, _), (.in, _), (.mentions, "me"), (.has, "link"), (.is, "thread"): continue
            case (.after, lastSeven): continue
            default:
                if !chosen.contains(where: { $0.0 == modifier }) {
                    chosen.append((modifier, "\(clause.excluded ? "-" : "")\(modifier.rawValue):\(value)"))
                }
            }
        }
        return chosen
    }

    /// Message history can limit a message or file search. People and rooms
    /// come from the directory, even while the message index is catching up.
    private var messageCoverage: SearchCoverageFacts {
        switch model.kind {
        case .messages, .files: model.coverage
        case .conversations, .people: .complete
        }
    }

    /// The coverage note: the facts given to the page and the page's ranking bound, 3.6.3's words.
    private func refreshNote(state: SearchPageState) {
        let failedFilter: Bool = if case .failed(let request) = state { keepsVisibleResults(during: request) } else { false }
        let sentences = if failedFilter {
            [SearchCoverageSentence(text: L10n.searchPageUnavailable(), link: .tryAgain)]
        } else if let historyNote, accountConnection == nil {
            [historyNote]
        } else {
            SearchPageWords.coverage(messageCoverage, now: model.now, calendar: model.calendar, locale: locale, connection: accountConnection)
        }
        let shows = !sentences.isEmpty
        note.isHidden = !shows
        let glyph: SymbolName = switch SearchCoverageGlyph.of(sentences, failedFilter: failedFilter) {
        case .shield: .checkmarkShield
        case .warning: .exclamationmarkTriangle
        }
        noteGlyph.image = FabricSymbol.image(SymbolUse(glyph, 13))
        noteGlyph.isHidden = !shows
        guard shows else {
            return
        }
        let segments = Self.noteSegments(sentences)
        let size = SearchPageMetrics.coverageFont
        let content = SearchResultLinkContent(
            segments,
            plain: [.font: FabricFont.font(size: size, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.searchSecondaryText)],
            linked: [.font: FabricFont.font(size: size, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.link)])
        note.show(content.text, links: content.links)
        note.setAccessibilityElement(true)
        note.setAccessibilityRole(.staticText)
        note.setAccessibilityLabel(content.text.string)
    }

    /// The note's words: its sentences in order, then their links, each once, after the last sentence and set apart by
    /// " · ", so no link runs into the sentence after it (a look read "…still downloading. Show Conversations Still
    /// preparing search: 50%…" as one sentence).
    static func noteSegments(_ sentences: [SearchCoverageSentence]) -> [SearchResultLinkContent.Segment] {
        guard let first = sentences.first else { return [] }
        let condensed = sentences.count > 1
        let lead = sentences.first(where: \.warns)?.text ?? (condensed ? L10n.searchPagePartialCoverage() : first.text)
        var segments = [SearchResultLinkContent.Segment(lead)]
        var links: [SearchCoverageLink] = condensed ? [.showConversations] : []
        for link in sentences.compactMap(\.link) where !links.contains(link) {
            links.append(link)
        }
        for (index, link) in links.enumerated() {
            segments.append(.init(index == 0 ? " " : " · "))
            segments.append(.init(link.words, link: noteLink(link)))
        }
        return segments
    }

    /// The link string of a note's link.
    static func noteLink(_ link: SearchCoverageLink) -> String {
        switch link {
        case .showConversations: "fabric-search:show-conversations"
        case .tryAgain: "fabric-search:try-again"
        }
    }

    /// The correction line (T4, T5).
    private func refreshCorrection(state: SearchPageState) {
        guard case .shown(let shown) = state, let shownCorrection = shown.correction else {
            correction.isHidden = true
            correctionAction.isHidden = true
            return
        }
        correctionAction.isHidden = false
        switch shownCorrection {
        case .showingInstead(let corrected, let typed):
            correction.isHidden = false
            let words = L10n.searchPageShowingInstead(corrected: UserText(corrected), typed: UserText(typed))
            let text = NSMutableAttributedString(
                string: words, attributes: [.font: correctionAction.titleFont, .foregroundColor: FabricColor.color(.bodyText)])
            let range = (words as NSString).range(of: corrected)
            if range.location != NSNotFound {
                text.addAttribute(.font, value: FabricFont.font(size: 13.5, weight: .bold, design: .standard), range: range)
            }
            correction.show(text, links: [])
            correction.setAccessibilityLabel(words)
            correctionAction.title = L10n.searchPageSearchInstead(typed: UserText(typed))
        case .didYouMean(let word, _):
            correction.isHidden = true
            correctionAction.title = L10n.searchPageDidYouMean(word: UserText(word))
        }
        correctionAction.setVoiceOverLabel(correctionAction.title)
    }

    private func roomLabels(_ items: [SearchResultItem]) -> [RoomId: RoomListItem.AddressLabel] {
        var rooms: [RoomId: (name: String, address: String?)] = [:]
        for item in items {
            switch item {
            case .message(let result):
                let name = switch result.context {
                case .room(let name, _), .thread(let name, _), .direct(let name?): name
                case .direct(nil): result.senderName
                }
                rooms[result.record.room] = (name, result.roomAddress)
            case .file(let file): rooms[file.room] = (file.roomName, file.roomAddress)
            case .conversation(let hit):
                let room = hit.conversation
                rooms[room.room] = (room.name, room.address)
            case .person: continue
            }
        }
        let (sidebar, own) = roomList()
        return RoomListItem.addressLabels(for: rooms, in: sidebar, own: own)
    }

    /// The results of `state`: cards, rows, skeletons, an empty state or the error.
    private func refreshList(state: SearchPageState, kind: SearchResultKind) {
        var items: [SearchResultItem] = []
        var empty: (title: String, hint: String, button: String?)?
        var unresolvedNow: SearchUnresolvedFilter?
        var showPlaceholders = false
        switch state {
        case .idle:
            displayedRequest = nil
        case .loading(let request, _):
            // Keep mounted results across a filter change until its answer arrives.
            if displayedRequest == request || keepsVisibleResults(during: request) {
                return
            }
            displayedRequest = nil
            showPlaceholders = loading?.timer == nil
        case .shown(let shown):
            displayedRequest = shown.request
            items = shown.items
            if let unresolved = shown.page.unresolved.first {
                empty = (Self.unresolved(unresolved), "", nil)
                unresolvedNow = unresolved
            } else if items.isEmpty && (kind == .people || kind == .conversations) {
                let filtered = model.text.hasFilters
                let hint = kind == .people ? L10n.searchPagePeopleHint() : L10n.searchPageConversationsHint()
                empty = (
                    kind == .people ? L10n.searchPageNoPeople() : L10n.searchPageNoConversations(),
                    filtered ? L10n.searchPageDirectoryFilterHint() : hint,
                    filtered ? L10n.searchPageClearFilters() : nil)
            } else if items.isEmpty {
                // Coverage already explains the progress beside the count.
                let partial = messageCoverage.downloading != nil || messageCoverage.indexingPercent != nil
                    || messageCoverage.queued > 0 || messageCoverage.waitingForKeys != nil
                let direct = directHistory
                empty = (
                    partial ? L10n.searchPageNothingYet() : L10n.searchPageNothing(),
                    direct.map { L10n.searchPageGapInRoom(name: UserText($0.name)) } ?? noResultsHint(partial: partial),
                    model.text.hasFilters ? L10n.searchPageClearFilters() : (direct == nil ? nil : L10n.searchPageLoadHistory())
                )
            }
        case .failed(let request):
            if keepsVisibleResults(during: request) { return }
            displayedRequest = nil
            let query = SearchConversationQuery(request.text, conversation: conversationName).shown
            empty = (L10n.searchPageQueryUnavailable(query: UserText(query)), "", L10n.searchTryAgain())
        }
        if showPlaceholders != !skeletons.isEmpty {
            skeletons.forEach { $0.removeFromSuperview() }
            skeletons = showPlaceholders ? (0..<SkeletonPlaceholderRow.Placement.searchCards).map { variant in
                SkeletonPlaceholderRow(.searchResult, variant: variant, plate: searchResultPlate()) { appearance in
                    FabricColor.resolved(.skeleton, in: DesignAppearance(appearance)).color
                }
            } : []
            skeletons.forEach(addContent)
        }
        emptyTitle.isHidden = empty == nil
        emptyHint.isHidden = empty?.hint.isEmpty ?? true
        emptyButton.isHidden = empty?.button == nil
        let failed = if case .failed = state { true } else { false }
        emptyButton.isEnabled = failed || directHistory == nil || canLoadHistory
        emptyGlyph.isHidden = !failed
        unresolvedShown = unresolvedNow
        candidates.isHidden = unresolvedNow?.candidates.isEmpty ?? true
        if let unresolvedNow, !unresolvedNow.candidates.isEmpty {
            showCandidates(of: unresolvedNow)
        }
        if let empty {
            emptyTitle.maximumNumberOfLines = failed ? 0 : 1
            emptyTitle.lineBreakMode = failed ? .byWordWrapping : .byTruncatingTail
            emptyTitle.cell?.wraps = failed
            emptyTitle.stringValue = empty.title
            emptyHint.attributedStringValue = stateText(
                empty.hint, role: .fullPageBody, colour: .fixed(.bodyText),
                appearance: DesignAppearance(view.effectiveAppearance, contrast: displayOptions.options.contrast), alignment: .center)
            emptyButton.showTitle(empty.button ?? "")
            if failed {
                // 3.6.8.6: 13 pt `metaText` after an outline triangle; never red.
                emptyTitle.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
                emptyTitle.textColor = FabricColor.color(.metaText)
            } else if unresolvedNow != nil {
                // S7: the sentence in 15 pt `bodyText` where the title would be.
                emptyTitle.font = FabricFont.font(size: 15, weight: .regular, design: .standard)
                emptyTitle.textColor = FabricColor.color(.bodyText)
            } else {
                emptyTitle.font = FabricFont.font(size: 17, weight: .bold, design: .standard)
                emptyTitle.textColor = FabricColor.color(.nameText)
            }
        }
        // Cards: keep the built ones (their Show More), drop the rest.
        let results = items.compactMap { item -> SearchMessageResult? in
            if case .message(let result) = item { result } else { nil }
        }
        let labels = roomLabels(items)
        if cards.map(\.result) != results || cards.contains(where: { $0.roomLabel != labels[$0.result.record.room] }) {
            let now = model.now
            let formatter = TimeFormatter(calendar: model.calendar, locale: locale)
            let style = RelativeTimeStyle(formatter: formatter)
            var kept: [EventId: SearchPageCardView] = [:]
            cards = results.map { result in
                let previous = built[result.record.event]
                let card: SearchPageCardView
                let label = labels[result.record.room]
                if let previous, previous.result == result, previous.roomLabel == label {
                    card = previous
                } else {
                    card = SearchPageCardView(result: result, now: now, style: style, formatter: formatter, locale: locale, roomLabel: label)
                    if previous?.whole == true { card.showWhole() }
                }
                card.grew = { [weak self, weak card] in
                    guard let self, let card else { return }
                    let wasVisible = scroll.contentView.documentVisibleRect.intersects(card.frame)
                    relayout()
                    if wasVisible { revealMatch(in: card) }
                }
                card.openReplies = { [weak self, weak card] in
                    guard let self, let card, self.built[card.result.record.event] === card else { return }
                    self.select(card.result.record.event)
                    self.openedReplies(card.result)
                }
                card.acted = { [weak self, weak card] action, button in
                    guard let self, let card else { return }
                    self.act(action, on: card.result, from: button)
                }
                card.clicked = { [weak self, weak card] clicks in
                    guard let self, let card, self.built[card.result.record.event] === card else { return }
                    self.chooseFromCard(card.result.record.event)
                    if clicks > 1 {
                        self.committed(card.result)
                    }
                }
                card.chosen = result.record.event == chosen
                card.opening = result.record.event == openingPreview
                card.hovered = result.record.event == hover.current
                if result.record.event == hover.offered { card.offerActions() }
                kept[result.record.event] = card
                if previous !== card { addContent(card) }
                return card
            }
            for (event, old) in built where kept[event] !== old { old.removeFromSuperview() }
            built = kept
            matchesChanged()
        }
        let line: String? = if case .shown(let shown) = state, !items.isEmpty { SearchPageWords.rankedLine(shown.page.ranked, locale: locale) } else { nil }
        rankedLine.isHidden = line == nil
        rankedLine.stringValue = line ?? ""
        // An image or coverage update can refresh the page without changing a
        // result. Preserve the native rows, including a press or accessibility focus.
        let listed = kind == .messages ? [] : items
        let names = listed.isEmpty ? [:] : labels
        let terms = listed.isEmpty ? "" : model.text.clearingFilters().text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard listed != rowItems || names != rowLabels || terms != rowQuery else {
            showFilePictures()
            return
        }
        rowItems = listed
        rowQuery = terms
        rowLabels = names
        rows.forEach { $0.removeFromSuperview() }
        let sharedStyle = RelativeTimeStyle(formatter: TimeFormatter(calendar: model.calendar, locale: locale))
        var files: [(event: EventId, row: SearchPageFileCard)] = []
        rows = rowItems.enumerated().compactMap { index, item in
            guard let row = SearchPageRow.make(item, now: model.now, style: sharedStyle, labels: labels, query: terms, avatars: avatars) else { return nil }
            let activate: () -> Void = { [weak self, weak row] in
                guard let self, let row, rows.indices.contains(index), rows[index] === row else { return }
                chooseRow(index, open: true)
            }
            if case .file(let hit) = item, let card = row as? SearchPageFileCard {
                files.append((hit.event, card))
                card.openResult = activate
            } else if let suggestion = row as? SearchPanelRowView {
                suggestion.pressed = activate
            }
            SearchPageRow.select(row, selected: selectedRow == SearchPageRow.key(item))
            return row
        }
        if case .shown = state, selectedIndex == nil { selectedRow = nil }
        fileRows = files
        rows.forEach(addContent)
        showFilePictures()
    }

    /// Retain the document only for a changed filter of the same query, category and order.
    private func keepsVisibleResults(during request: SearchPageRequest) -> Bool {
        guard let before = displayedRequest, before.kind == request.kind, before.sort == request.sort,
            before.text != request.text, !cards.isEmpty || !rows.isEmpty
        else {
            return false
        }
        let original = SearchFilterText(before.text).clearingFilters().text.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = SearchFilterText(request.text).clearingFilters().text.trimmingCharacters(in: .whitespacesAndNewlines)
        return original == current
    }

    // MARK: Drawing messages as their conversations do

    /// The read items: their cards can describe them immediately, then their text and pictures are prepared for display.
    private func followItems(_ items: [EventId: TimelineItem]) {
        // Cards drawn from their records alone want their senders' photos too (LEAD-2), so cards, not stored items,
        // decide whether there is anything to follow.
        guard let messageRows, !cards.isEmpty else {
            return
        }
        let shown = cards.map { items[$0.result.record.event] ?? $0.recordRow }
        // A pill names the person as the conversation does: the senders' member names are learned before the text is
        // laid out, as a shown conversation teaches them (`TimelineViewController.senderNames(in:)`).
        messageRows.textLayout.names.learn(people: TimelineViewController.senderNames(in: shown))
        let context = messageRows.context
        for (card, item) in zip(cards, shown) {
            card.describe(item, in: context)
            messageRows.textLayout.names.learn(people: model.mentionedNames(of: card.result.record.event))
        }
        messageRows.people?.want(TimelinePeoplePhotos.wanted(by: shown, intro: .unknown))
    }

    /// A person's picture arriving lays the page out again.
    private func followPhotos() {
        messageRows?.people?.onPhoto = { [weak self] _ in self?.relayout() }
    }

    /// The layout width of a card's row text, once the cards have a width.
    private var rowLayoutWidth: LayoutWidth? {
        guard cardWidth > 0 else {
            return nil
        }
        return try? LayoutWidth(points: Double(SearchPageCardView.rowTextWidth(cardWidth)))
    }

    /// Measures and prepares the shown messages' text off the main actor, then lays the page out again, and once more
    /// for what changed meanwhile; a pass never repeats the rows of the passes before it (`done`), so text the caches
    /// let go of again is not typeset again and again, redrawing the page without end.
    private func startTextLayout(skipping done: Set<LayoutKey> = []) {
        guard let messageRows, !textLayoutRunning, let width = rowLayoutWidth else {
            return
        }
        var byTimeline: [TimelineKey: [TimelineItem]] = [:]
        var wordsByRow: [TimelineRowID: [String]] = [:]
        for card in cards {
            let item = rowItem(of: card)
            byTimeline[messageRows.layoutTimeline(of: card.result.record.room), default: []].append(item)
            wordsByRow[item.id] = Self.markedWords(of: card.result)
        }
        let layout = messageRows.textLayout
        let highlighting: (TimelineItem) -> [String] = { wordsByRow[$0.id] ?? [] }
        let work = byTimeline.map { key, items in
            (key, layout.unmeasured(items, in: key, width: width, highlighting: highlighting).filter { !done.contains($0.key) },
             layout.unprepared(items, in: key, width: width, highlighting: highlighting).filter { !done.contains($0.key) })
        }.filter { !$0.1.isEmpty || !$0.2.isEmpty }
        guard !work.isEmpty else {
            return
        }
        textLayoutRunning = true
        let passed = done.union(work.flatMap { $0.1.map(\.key) + $0.2.map(\.key) })
        tasks.spawn { [weak self] in
            for (key, unmeasured, unprepared) in work {
                await layout.measure(unmeasured, in: key)
                await layout.prepare(unprepared, in: key)
            }
            guard let self else {
                return
            }
            self.textLayoutRunning = false
            self.relayout()
            self.textLaidOut()
            self.startTextLayout(skipping: passed)
        }
    }

    /// The message a card draws, without its time, replies and reactions: the event as its conversation classifies it, or for a hit
    /// this Mac does not hold (found on the server, or let go of), the row the record makes. Every card is drawn from
    /// one of these by the same row (the owner's report of 2026-11-24).
    func rowItem(of card: SearchPageCardView) -> TimelineItem {
        let item = model.item(of: card.result.record.event) ?? card.recordRow
        // The card draws the date, the replies and the reactions itself, where Slack's result card puts them.
        return item.withHeader {
            $0.time = ""
            $0.thread = .none
            $0.reactions = []
        }
    }

    /// Measures a result's message and gives its card the row before the card is placed.
    func cardHeight(_ card: SearchPageCardView, width: CGFloat) -> CGFloat {
        cardWidth = width
        guard let messageRows, let layoutWidth = rowLayoutWidth else {
            card.showRow(nil, height: 0, cut: false, marks: [])
            return card.height(at: width)
        }
        let event = card.result.record.event
        let held = rowItem(of: card)
        // A file is drawn as Slack's result draws it: its caption as the text, the file as a card under it.
        let fileRow = held.searchFileRow
        let item = fileRow?.row ?? held
        let words = Self.markedWords(of: card.result)
        let files: [SearchPageFileCard]
        if let fileRow, case .media(let media) = held.content {
            files = [embeddedFile(in: card, media: media, kind: fileRow.file.kind, words: words)]
        } else {
            files = []
        }
        files.first?.showPicture(messageRows.media.image(for: held.id))
        let key = messageRows.layoutTimeline(of: card.result.record.room)
        let layout = messageRows.textLayout
        // A file without a caption has no text line: its card follows the name line.
        let captionless = fileRow?.captioned == false
        var full = captionless ? nil : layout.preparedText(of: item, in: key, width: layoutWidth, highlighting: words)
        // Every card is typeset before it is placed, on screen or not: a card placed at a guessed height jumped to its
        // real one when it was scrolled to (Find Previous wrapping to the last result).
        if full == nil, !captionless, let row = layout.textRow(for: item, width: layoutWidth, highlighting: words) {
            _ = layout.prepareNow(row, in: key)
            full = layout.preparedText(of: item, in: key, width: layoutWidth, highlighting: words)
        }
        // A picture or file without a caption has no text to measure: its row is the media alone, as in Pins.
        let textless = captionless || (full == nil && layout.textRow(for: item, width: layoutWidth, highlighting: words) == nil)
        let measured = captionless ? 0 : full?.size.height ?? layout.textHeight(of: item, in: key, width: layoutWidth, highlighting: words) ?? (textless ? 0 : nil)
        let shown = full.map { full -> PreparedText in
            guard !card.whole else {
                return full
            }
            return foldedText(of: item, width: layoutWidth, words: words, full: full, layout: layout)
        }
        let textHeight = shown?.size.height ?? measured ?? 0
        let cut = (full?.size.height ?? 0) > textHeight + 0.5
        // Show more follows the folded text's last line, a space after it, as Slack's does.
        card.foldAfter = shown?.lines.last.map { line in
            let top = TimelineRowMetrics.contentTop(of: item, textWidth: CGFloat(layoutWidth.points))
            let leading = TimelineRowMetrics.textLeading
            return (leading + CGFloat(line.origin.x + line.metrics.width) + SearchPageMetrics.foldGap, top + CGFloat(line.origin.y), leading + CGFloat(layoutWidth.points))
        }
        let handler = rowHandlers[event] ?? SearchPageRowHandler(
            timeline: messageRows.timeline(of: card.result.record.room), opens: { [weak self] target, timeline in self?.opensRegion(target, timeline) },
            retry: { item in messageRows.media.retry(item.id) })
        rowHandlers[event] = handler
        let rowHeight = TimelineRowMetrics.height(of: item, textHeight: textHeight, textWidth: CGFloat(layoutWidth.points), locale: messageRows.locale)
        let configuration = TimelineRowConfiguration(
            item: item, prepared: shown, textHeight: textHeight, image: messageRows.media.image(for: item.id), context: messageRows.context, handler: handler,
            photos: messageRows.people?.images ?? [:])
        card.showRow(configuration, height: rowHeight, cut: cut, marks: words, files: files, textless: captionless, available: CGFloat(layoutWidth.points))
        card.showPills(for: model.item(of: event).flatMap { TimelineRowHeader.header(of: $0.content) })
        return card.height(at: width)
    }

    /// The surrounding result already offers Share, More and Go to Message.
    /// Only the tile opens the attachment. Recheck the current item before acting.
    private func embeddedFile(in card: SearchPageCardView, media: MediaItem, kind: SearchFileKind, words: [String]) -> SearchPageFileCard {
        let file = SearchAttachment(name: media.shownName, kind: kind)
        let detail = TimelineRowLines.fileDetail(of: media, name: file.name)
        if let shown = card.fileCards.first, shown.file == file, shown.shared.stringValue == detail { return shown }
        let tile = SearchPageFileCard(file: file, shared: detail, marks: words) { [weak self, weak card] in
            guard let self, let card, case .media(let current) = rowItem(of: card).content else { return }
            savedFile(current, card.result)
        }
        tile.openResult = { [weak self, weak card] in
            guard let self, let card, case .media(let current) = rowItem(of: card).content else { return }
            FormKit.window(of: document)?.makeFirstResponder(document)
            if let pictures = pictures(opening: card.result.record.event) {
                openedPictures(pictures)
            } else {
                openedFile(current, card.result.record.room)
            }
        }
        return tile
    }

    /// Keep short posts and checklists intact. On longer posts keep one
    /// contiguous passage of the original layout, including the matching line.
    private func foldedText(of item: TimelineItem, width: LayoutWidth, words: [String], full: PreparedText, layout: TimelineTextLayout) -> PreparedText {
        let count = SearchPageMetrics.bodyLines
        guard full.lines.count > 2 * count else { return full }
        let key = layout.textRow(for: item, width: width, highlighting: words)?.key
        if let key, let text = foldedTexts[key] { return text }
        let text: PreparedText
        if let line = Self.firstMarkLine(in: full, marks: words), line >= count {
            let first = min(line - 1, full.lines.count - count)
            let offset = full.lines[first].range.utf16Range.lowerBound
            let excerpt = layout.excerpt(of: item, width: width, highlighting: words, from: offset)
            text = excerpt?.limited(toLines: count) ?? full.window(fromLine: first, count: count)
        } else {
            text = full.limited(toLines: count)
        }
        if foldedTexts.count > 400 { foldedTexts.removeAll() }
        if let key { foldedTexts[key] = text }
        return text
    }

    /// The index of the line of `full` where the first of `marks` starts; nil when none is in it.
    static func firstMarkLine(in full: PreparedText, marks: [String]) -> Int? {
        let string = full.attributedString.string
        let starts = SearchSuggestionRules.matchedRanges(in: string, query: marks.joined(separator: " ")).map { NSRange($0, in: string).location }
        guard let first = starts.min() else {
            return nil
        }
        return full.lines.firstIndex { $0.range.utf16Range.contains(first) }
    }

    /// The words a result's row marks: its matched spans as the message has them.
    package static func markedWords(of result: SearchMessageResult) -> [String] {
        let text = result.record.text as NSString
        var words: [String] = []
        for span in result.matches where span.range.upperBound <= text.length {
            let word = text.substring(with: NSRange(location: span.range.lowerBound, length: span.range.count))
            if !words.contains(word) {
                words.append(word)
            }
        }
        return words
    }

    /// The media of the cards' rows and the Files rows follow where they are on the page.
    func followMedia() {
        guard let messageRows else {
            return
        }
        let items = model.items
        let frames = cards.compactMap { card in items[card.result.record.event].map { RowFrame(item: $0, rect: card.frame) } }
            + fileRows.compactMap { file in items[file.event].map { RowFrame(item: $0, rect: file.row.frame) } }
        messageRows.media.viewportChanged(frames: frames, viewport: document.visibleRect)
        showFilePictures()
    }

    /// Each Files row shows its file's picture once its conversation's media has it, and its glyph until then (C-62).
    func showFilePictures() {
        let items = model.items
        for file in fileRows {
            file.row.showPicture(items[file.event].flatMap { messageRows?.media.image(for: $0.id) })
        }
        for card in cards {
            card.fileCards.first?.showPicture(items[card.result.record.event].flatMap { messageRows?.media.image(for: $0.id) })
        }
    }

    /// The link of the candidate at `index`.
    package static func candidateLink(_ index: Int) -> String {
        "fabric-search:candidate:\(index)"
    }

    /// The closest matches of `filter`, centred, each a link, separated by middle dots.
    private func showCandidates(of filter: SearchUnresolvedFilter) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let plain: [NSAttributedString.Key: Any] = [
            .font: FabricFont.font(size: 15, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.metaText), .paragraphStyle: paragraph,
        ]
        var segments: [SearchResultLinkContent.Segment] = []
        for (index, candidate) in filter.candidates.enumerated() {
            if index > 0 {
                segments.append(.init(" · "))
            }
            segments.append(.init(candidate.name, link: Self.candidateLink(index)))
        }
        let content = SearchResultLinkContent(segments, plain: plain, linked: [.foregroundColor: FabricColor.color(.link)])
        candidates.show(content.text, links: content.links)
        candidates.setAccessibilityElement(true)
        candidates.setAccessibilityRole(.group)
        candidates.setAccessibilityLabel(content.text.string)
    }

    /// A closest match was chosen: it is written in the unresolved filter's place.
    private func followCandidate(_ link: String) {
        guard let filter = unresolvedShown else {
            return
        }
        for (index, candidate) in filter.candidates.enumerated() where Self.candidateLink(index) == link {
            model.resolve(filter.modifier, filter.value, to: candidate.value)
        }
    }

    /// An unresolved filter's sentence (S7).
    private static func unresolved(_ filter: SearchUnresolvedFilter) -> String {
        switch filter.modifier {
        case .from, .with, .mentions: L10n.searchPageNoPerson(name: UserText(filter.value))
        case .in: L10n.searchPageNoConversation(name: UserText(filter.value.hasPrefix("!") ? L10n.searchUnnamedConversation() : filter.value))
        default: L10n.searchPageUnreadableDate(value: UserText(filter.value))
        }
    }

    /// Announces the count of `shown` once for its search, kind and order, as soon as that count is known and while
    /// VoiceOver runs (DESIGN.md 3.6.8.6: "25 results" when the page opens, and the new count when a filter or the
    /// sort changes it; 3.32.6's medium priority).
    private func announceCount(of shown: SearchPageShown) {
        guard shown.request != announcedRequest else {
            return
        }
        announcedRequest = shown.request
        guard let poster, case .running = screenReader?.state else {
            return
        }
        poster.announce(countLine.stringValue, priority: .medium, from: countLine)
    }

    /// Returns once the page's own work has returned (the skeleton timer, its text layout, a follow of the model): the
    /// event-driven wait of a test, as the field's `settled()`.
    package func settled() async {
        await tasks.settled()
    }

    /// Registers this page's controls while it is the current open results page.
    package func installShortcuts(in dispatcher: ShortcutDispatcher, isCurrent: @escaping () -> Bool) {
        for (command, role) in SearchCallFileShortcuts.searchResultChips {
            dispatcher.register(command, isInScope: isCurrent, isEnabled: { [weak self] in
                self?.shortcutAction(for: role) != nil
            }, perform: { [weak self] in
                self?.shortcutAction(for: role)?()
            })
        }
        let moreIsShown = { [weak self] in self?.moreFilterAnchor != nil }
        for (command, preset) in SearchCallFileShortcuts.searchResultDates {
            dispatcher.register(command, isInScope: isCurrent, isEnabled: moreIsShown,
                                perform: { [weak self] in self?.model.choose(preset) })
        }
        dispatcher.register(SearchCallFileShortcuts.searchResultCustomRange, isInScope: isCurrent, isEnabled: { [weak self] in
            moreIsShown() && self?.chooseDateRange != nil
        }, perform: { [weak self] in self?.chooseCustomRange() })
        for (command, modifier, value) in SearchCallFileShortcuts.searchResultMoreChoices {
            dispatcher.register(command, isInScope: isCurrent, isEnabled: { [weak self] in
                guard let self, moreIsShown() else { return false }
                return modifier != .type || model.kind == .files
            }, perform: { [weak self] in self?.toggleValue(modifier, value: value) })
        }
        for (command, modifier) in SearchCallFileShortcuts.searchResultPeopleFilters {
            dispatcher.register(command, isInScope: isCurrent, isEnabled: moreIsShown,
                                perform: { [weak self] in self?.showPeopleFilter(modifier) })
        }
        for (command, sort) in SearchCallFileShortcuts.searchSorts {
            dispatcher.register(command, isInScope: isCurrent, isEnabled: { [weak self] in self?.model.sorts.contains(sort) == true },
                                perform: { [weak self] in self?.model.choose(sort) })
        }
        for (command, kind) in SearchCallFileShortcuts.searchCategories {
            dispatcher.register(command, isInScope: isCurrent, isEnabled: { [weak self] in self?.model.kind != kind },
                                perform: { [weak self] in self?.model.choose(kind) })
        }
        dispatcher.register(SearchCallFileShortcuts.openSearchResult, isInScope: isCurrent, isEnabled: { [weak self] in self?.hasSelection == true },
                            perform: { [weak self] in self?.commitChosen() })
        dispatcher.register(SearchCallFileShortcuts.closeSearchResults, isInScope: isCurrent, isEnabled: { true },
                            perform: { [weak self] in self?.escaped() })
        dispatcher.register(SearchCallFileShortcuts.clearSearchFilters, isInScope: isCurrent,
                            isEnabled: { [weak self] in self?.model.text.hasFilters == true },
                            perform: { [weak self] in self?.clearPressed(nil) })
        dispatcher.register(SearchCallFileShortcuts.searchSpelling, isInScope: isCurrent,
                            isEnabled: { [weak self] in self?.correctionAction.isHidden == false },
                            perform: { [weak self] in self?.correctionPressed(nil) })
        dispatcher.register(SearchCallFileShortcuts.retryResults, isInScope: isCurrent, isEnabled: { [weak self] in
            if case .failed? = self?.model.state { return true }
            return false
        }, perform: { [weak self] in self?.model.retry() })
        dispatcher.register(SearchCallFileShortcuts.loadMoreResults, isInScope: isCurrent, isEnabled: { [weak self] in
            guard case .shown(let shown)? = self?.model.state else { return false }
            return shown.page.next != nil && !shown.loadingMore
        }, perform: { [weak self] in self?.model.loadMore() })
        dispatcher.register(SearchCallFileShortcuts.expandSearchResult, isInScope: isCurrent,
                            isEnabled: { [weak self] in self?.selectedFoldedCard != nil },
                            perform: { [weak self] in self?.selectedFoldedCard?.showWhole() })
        dispatcher.register(SearchCallFileShortcuts.removeFocusedFilter, isInScope: isCurrent,
                            isEnabled: { [weak self] in self?.focusedRemovableFilter != nil }, perform: { [weak self] in
            guard let self, let chip = focusedRemovableFilter else { return }
            model.remove(chip)
        })
        dispatcher.register(SearchCallFileShortcuts.closeSearchFacet, isInScope: isCurrent,
                            isEnabled: { [weak self] in self?.popover != nil }, perform: { [weak self] in self?.closePopover() })
    }

    /// The selected card while it shows Show More.
    private var selectedFoldedCard: SearchPageCardView? {
        guard let chosen, let card = cards.first(where: { $0.result.record.event == chosen }), card.folded, !card.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        return card
    }

    /// The chosen filter chip the user has focused.
    private var focusedRemovableFilter: SearchModifier? {
        guard let chip = FormKit.window(of: view)?.firstResponder as? SearchFilterChip,
              chips.contains(where: { $0 === chip }), chip.isEnabled, case .chosen(let modifier) = chip.role else { return nil }
        return modifier
    }

    /// The visible results filter action, including Link when it is offered only in More.
    private func shortcutAction(for role: SearchChipRole) -> (() -> Void)? {
        if let chip = chips.first(where: { $0.role == role && !$0.isHidden && $0.isEnabled }) {
            return { [weak self] in self?.chipPressed(chip) }
        }
        if role == .toggle(.hasLink), moreFilterAnchor != nil {
            return { [weak self] in self?.toggleValue(.has, value: "link") }
        }
        return nil
    }

    // MARK: Choosing

    /// An action over a hovered card: Show beside, Forward, Go to message or its menu.
    private func act(_ action: SearchPageCardAction, on result: SearchMessageResult, from button: NSView) {
        switch action {
        case .showBeside:
            chooseFromCard(result.record.event)
        case .forward:
            forwarded(result)
        case .goToMessage:
            committed(result)
        case .more:
            menuResult = result
            let menu = NSMenu()
            let copy = NSMenuItem(title: L10n.messageMenuCopyLink(), action: #selector(copyLinkChosen), keyEquivalent: "")
            copy.target = self
            let forward = NSMenuItem(title: L10n.messageMenuForward(), action: #selector(forwardChosen), keyEquivalent: "")
            forward.target = self
            menu.items = [copy, forward]
            MenuCard.show(menu, from: button)
        }
    }

    /// Copy link in a card's menu.
    @objc private func copyLinkChosen() {
        if let menuResult { copiedLink(menuResult) }
    }

    /// Forward message… in a card's menu.
    @objc private func forwardChosen() {
        if let menuResult { forwarded(menuResult) }
    }

    /// A click or an accessibility press starts working in the list. Up and Return
    /// belong to that result even while its conversation is being prepared.
    private func chooseFromCard(_ event: EventId) {
        FormKit.window(of: document)?.makeFirstResponder(document)
        choose(event)
    }

    /// Chooses the card of `event` and shows it beside the results (S18).
    package func choose(_ event: EventId) {
        guard let card = built[event] else {
            return
        }
        select(event)
        opened(card.result)
        view.layoutSubtreeIfNeeded()
        reveal(card)
    }

    /// Selects the event now or when its card comes into view. Navigation belongs to the caller.
    package func select(_ event: EventId?) {
        cancelPendingStep()
        if let index = selectedIndex { SearchPageRow.select(rows[index], selected: false) }
        selectedRow = nil
        guard chosen != event else { return }
        if let chosen { built[chosen]?.chosen = false }
        chosen = event
        if let event { built[event]?.chosen = true }
    }

    /// Expanding a late hit can move it several screens away. Leave a visible
    /// match in place, otherwise show the hit with context on either side.
    @discardableResult
    private func revealMatch(in card: SearchPageCardView) -> Bool {
        card.layoutSubtreeIfNeeded()
        let text = card.row.textView
        let visible = scroll.contentView.documentVisibleRect
        guard visible.height > 0, let hit = text.matchedRanges.first,
            let box = text.text?.selectionRects(for: hit).first?.cgRect else { return false }
        let mark = text.convert(box, to: document)
        if mark.minY < visible.minY || mark.maxY > visible.maxY {
            scrollOffset = CGPoint(x: 0, y: floor(mark.midY - visible.height / 2))
        }
        return true
    }

    /// For a card taller than the viewport, show the match or the start of the card.
    private func reveal(_ card: SearchPageCardView) {
        let visible = scroll.contentView.documentVisibleRect
        let frame = card.frame
        guard visible.height > 0, !frame.isEmpty, !visible.contains(frame) else {
            return
        }
        if frame.height > visible.height, revealMatch(in: card) { return }
        let y = frame.height > visible.height || frame.minY < visible.minY ? floor(frame.minY) : ceil(frame.maxY - visible.height)
        scrollOffset = CGPoint(x: 0, y: y)
    }

    /// Where the page is scrolled to, which Back and Forward keep (3.6.8.3).
    package var scrollOffset: CGPoint {
        get { scroll.contentView.bounds.origin }
        set {
            let clip = scroll.contentView
            let maximum = max(document.frame.height - clip.bounds.height, 0)
            clip.scroll(to: CGPoint(x: 0, y: min(max(newValue.y, 0), maximum)))
            scroll.reflectScrolledClipView(clip)
        }
    }

    /// Shows the chosen card's message beside the results again (Forward).
    package func reopenChosen() {
        if let chosen {
            choose(chosen)
        }
    }

    /// A Down immediately following Return belongs to the submitted query, even if
    /// the result list hasn't caught up or is still showing the previous query.
    package var canEnterResults: Bool {
        if case .loading = model.state { return true }
        followIfStale()
        return hasResults
    }

    package var hasResults: Bool { !cards.isEmpty || !rows.isEmpty }
    private var hasSelection: Bool { selectedIndex != nil || (chosen.map { built[$0] != nil } ?? false) }

    package func cancelPendingStep() {
        pendingStep = nil
    }

    private func applyPendingStep(for request: SearchPageRequest) {
        guard let pendingStep, displayedRequest == request,
            case .shown(let shown) = model.state, shown.request == request else { return }
        cancelPendingStep()
        guard pendingStep.request == request, hasResults, !document.isHiddenOrHasHiddenAncestor,
            let focus = FormKit.window(of: document)?.firstResponder, ObjectIdentifier(focus) == pendingStep.focus
        else { return }
        let count = rows.isEmpty ? cards.count : rows.count
        let index = pendingStep.wrap ? (pendingStep.index % count + count) % count : min(pendingStep.index, count - 1)
        if !rows.isEmpty {
            chooseRow(index, open: pendingStep.commit)
            return
        }
        let card = cards[index]
        if pendingStep.commit {
            // Back must find the same selected row even if the preview never needed to open.
            hover.pauseUntilPointerMoves()
            select(card.result.record.event)
            reveal(card)
            committed(card.result)
        } else {
            step(to: card)
        }
    }

    /// Chooses and announces the next (`step` 1) or previous (-1) card. Find wraps around the listed results.
    package func step(_ step: Int, wrapping: Bool = false) {
        let focus = FormKit.window(of: document)?.firstResponder
        if let pending = pendingStep, let focus, ObjectIdentifier(focus) == pending.focus {
            if !pending.commit {
                let index = pending.index + step
                pendingStep?.index = pending.wrap || wrapping ? index : max(0, index)
                pendingStep?.wrap = pending.wrap || wrapping
            }
            return
        }
        cancelPendingStep()
        if case .loading(let request, _) = model.state {
            // Find can start in the field immediately after submission, in
            // either direction. Arrow navigation belongs to the list itself.
            if let focus, wrapping || (step > 0 && focus === document) {
                pendingStep = (request, step > 0 ? 0 : -1, wrapping, ObjectIdentifier(focus), false)
            }
            return
        }
        followIfStale()
        let count = rows.isEmpty ? cards.count : rows.count
        guard count > 0 else { return }
        let current = rows.isEmpty ? cards.firstIndex { $0.result.record.event == chosen } : selectedIndex
        var index = current.map { $0 + step } ?? (step > 0 ? 0 : count - 1)
        if wrapping, !(0..<count).contains(index) { index = step > 0 ? 0 : count - 1 }
        guard (0..<count).contains(index) else { return }
        if rows.isEmpty { self.step(to: cards[index]) }
        else { chooseRow(index, open: false) }
    }

    /// Moving the highlight never navigates or requests an attachment.
    private func chooseRow(_ index: Int, open: Bool) {
        guard rows.indices.contains(index), rowItems.indices.contains(index),
            case .shown(let shown) = model.state, shown.request == displayedRequest else { return }
        let item = rowItems[index]
        let row = rows[index]
        select(nil)
        selectedRow = SearchPageRow.key(item)
        SearchPageRow.select(row, selected: true)
        row.scrollToVisible(row.bounds)
        guard open else {
            if case .running = screenReader?.state, let label = row.accessibilityLabel() {
                poster?.announce(label, priority: .medium, from: row)
            }
            return
        }
        FormKit.window(of: document)?.makeFirstResponder(document)
        switch item {
        case .conversation(let hit):
            let room = hit.conversation
            if room.mark == .space && room.membership == .joined { openedSpace(room) }
            else { openedConversation(room.room) }
        case .person(let hit): openedProfile(SearchPerson(user: hit.user, name: hit.name))
        case .file(let file):
            if let pictures = pictures(opening: file.event) {
                openedPictures(pictures)
            } else if case .media(let media)? = model.item(of: file.event)?.content {
                openedFile(media, file.room)
            } else {
                openedFileMessage(file)
            }
        case .message: break
        }
    }

    /// Page through the readable pictures in result order, without falling back
    /// to unrelated media from the room that happened to contain the first hit.
    private func pictures(opening event: EventId) -> MediaViewerSequence? {
        guard let account = messageRows?.account else { return nil }
        let pictures: [MediaViewerItem] = (cards.isEmpty ? rowItems : cards.map { .message($0.result) }).compactMap { hit in
            let event: EventId
            let room: RoomId
            let thread: ThreadSelection
            switch hit {
            case .file(let file):
                (event, room, thread) = (file.event, file.room, file.thread)
            case .message(let result):
                (event, room, thread) = (result.record.event, result.record.room, result.record.thread)
            case .conversation, .person: return nil
            }
            guard case .media(let media)? = model.item(of: event)?.content,
                  var picture = MediaViewerItem(media), picture.id == event else { return nil }
            picture.searchOrigin = TimelineKey(account: account, room: room, thread: thread)
            return picture
        }
        guard let index = pictures.firstIndex(where: { $0.id == event }) else { return nil }
        return MediaViewerSequence(items: pictures, index: index)
    }

    /// Return from the viewer to the last picture visited, even after paging.
    package func revealFile(_ event: EventId, keepingPreview: Bool) {
        if let card = cards.first(where: { $0.result.record.event == event }), let file = card.fileCards.first {
            // A side-by-side selection still names the visible conversation.
            // Otherwise continue keyboard traversal from the last picture seen.
            if !keepingPreview { select(event) }
            file.scrollToVisible(file.bounds)
            return
        }
        guard let index = rowItems.firstIndex(where: { SearchPageRow.key($0) == .file(event) }) else { return }
        select(nil)
        selectedRow = .file(event)
        SearchPageRow.select(rows[index], selected: true)
        rows[index].scrollToVisible(rows[index].bounds)
    }

    private func step(to card: SearchPageCardView) {
        hover.pauseUntilPointerMoves()
        choose(card.result.record.event)
        if case .running = screenReader?.state {
            poster?.announce(card.spoken, priority: .medium, from: card)
        }
    }

    /// Opens the chosen card's message as the window's conversation (Return).
    package func commitChosen() {
        if pendingStep != nil {
            pendingStep?.commit = true
            return
        }
        if let index = selectedIndex {
            chooseRow(index, open: true)
            return
        }
        guard let card = cards.first(where: { $0.result.record.event == chosen }) else {
            return
        }
        committed(card.result)
    }

    /// The page scrolled: near the end, the next page is asked for.
    private func scrolled() {
        positionFacet()
        hover.recompute()
        document.noteFocusRingMaskChanged()
        let visible = scroll.contentView.bounds
        if visible.maxY > document.frame.height - 400 {
            model.loadMore()
        }
    }

    // MARK: The row's actions

    /// A chip was pressed.
    @objc private func chipPressed(_ sender: SearchFilterChip) {
        switch sender.role {
        case .from: openFacet(.people, under: sender)
        case .in: openFacet(.conversations, under: sender)
        case .toggle(let toggle): model.toggle(toggle)
        case .more:
            sender.opened = true
            let offset = SearchPageMetrics.moreMenuOffset(chipHeight: sender.bounds.height)
            popMenu(moreMenu(), in: sender, at: offset, least: SearchPageMetrics.moreMenuWidth) { [weak sender] in sender?.opened = false }
        case .chosen(let modifier): model.remove(modifier)
        }
    }

    /// The sort menu: Most Relevant (default), Newest, Oldest.
    package func sortMenu() -> NSMenu {
        let menu = NSMenu()
        let defaultSort = model.sorts.contains(.relevance) ? .relevance : model.sorts.first
        for sort in model.sorts {
            let name = SearchPageWords.sort(sort)
            let title = sort == defaultSort ? L10n.searchPageDefaultSort(order: name) : name
            let item = NSMenuItem(title: title, action: #selector(sortChosen(_:)), keyEquivalent: "")
            item.identifier = MenuCard.option
            item.target = self
            item.representedObject = sort
            item.state = sort == model.sort ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// More's menu as Slack's filter card, each checkbox ticked while its filter is on: With people (the people
    /// picker writing `with:`); Message has (File, Link and Fabric's other `has:` values); Message is (A direct message,
    /// In a thread, Pinned, and Mentions…, the picker writing `mentions:`); Date (its presets, then Range…); and File
    /// type while Files is chosen.
    package func moreMenu() -> NSMenu {
        let menu = Self.filterMenu()
        let text = model.text
        let peopleCommands = Dictionary(uniqueKeysWithValues: SearchCallFileShortcuts.searchResultPeopleFilters.map { ($0.1, $0.0) })
        func people(_ modifier: SearchModifier, _ words: String) -> NSMenuItem {
            let item = NSMenuItem(title: words, action: #selector(peopleChosen(_:)), keyEquivalent: "")
            if let command = peopleCommands[modifier] {
                ShortcutBindings.shared.showKey(for: command, in: item)
            }
            item.target = self
            item.representedObject = modifier
            item.state = text.values(of: modifier).isEmpty ? .off : .on
            return item
        }
        let with = people(.with, L10n.searchPageMoreWithPeople())
        with.identifier = MenuCard.picker
        with.image = Self.moreGlyph(.user)
        menu.addItem(with)

        let holds = Self.filterMenu()
        let link = moreItem(L10n.searchPageMoreHasLink(), MoreChoice(modifier: .has, value: "link"), on: text.holds(.has, "link"))
        if let command = SearchCallFileShortcuts.searchResultChips.first(where: { $0.1 == .toggle(.hasLink) })?.0 {
            ShortcutBindings.shared.showKey(for: command, in: link)
        }
        let kinds = Self.filterMenu()
        let types = Self.filterMenu()
        var pinned: NSMenuItem?
        var direct: NSMenuItem?
        for (command, modifier, value) in SearchCallFileShortcuts.searchResultMoreChoices {
            let item = moreItem(ShortcutCatalog.title(command), MoreChoice(modifier: modifier, value: value), on: text.holds(modifier, value))
            ShortcutBindings.shared.showKey(for: command, in: item)
            switch (modifier, value) {
            case (.has, "pin"): pinned = item
            case (.has, _): holds.addItem(item)
            case (.type, _): types.addItem(item)
            case (.is, _): direct = item
            default: break
            }
        }
        // Slack lists Link straight after File.
        holds.insertItem(link, at: min(1, holds.items.count))
        let thread = moreItem(L10n.searchPageMoreInThread(), MoreChoice(modifier: .is, value: "thread"), on: text.holds(.is, "thread"))
        for item in [direct, thread, pinned].compactMap({ $0 }) {
            kinds.addItem(item)
        }
        let mentions = people(.mentions, peopleCommands[.mentions].map(ShortcutCatalog.title) ?? L10n.searchPageMoreMentions())
        MenuCard.makeCheckbox(mentions)
        mentions.identifier = MenuCard.picker
        kinds.addItem(mentions)
        for item in holds.items + kinds.items + types.items where item !== mentions {
            MenuCard.makeCheckbox(item)
        }
        menu.addItem(Self.submenu(L10n.searchPageMoreMessageHas(), holds, glyph: .searchMessage))
        menu.addItem(Self.submenu(L10n.searchPageMoreMessageIs(), kinds, glyph: .searchMessage))

        let dates = Self.filterMenu()
        let preset = model.datePreset
        for (command, choice) in SearchCallFileShortcuts.searchResultDates {
            let item = NSMenuItem(title: ShortcutCatalog.title(command), action: #selector(dateChosen(_:)), keyEquivalent: "")
            ShortcutBindings.shared.showKey(for: command, in: item)
            item.identifier = MenuCard.option
            item.target = self
            item.representedObject = choice
            item.state = preset == choice ? .on : .off
            dates.addItem(item)
        }
        if chooseDateRange != nil {
            let command = SearchCallFileShortcuts.searchResultCustomRange
            let item = NSMenuItem(title: ShortcutCatalog.title(command), action: #selector(customRangeChosen(_:)), keyEquivalent: "")
            ShortcutBindings.shared.showKey(for: command, in: item)
            item.identifier = MenuCard.option
            item.target = self
            item.state = preset == nil && model.customRange != nil ? .on : .off
            dates.addItem(.separator())
            dates.addItem(item)
        }
        menu.addItem(Self.submenu(L10n.searchPageMoreDate(), dates, glyph: .calendar))
        if model.kind == .files {
            menu.addItem(Self.submenu(L10n.searchPageMoreType(), types, glyph: .fileType))
        }
        return menu
    }

    /// An empty menu drawn as Slack's filter card, as wide as Slack's.
    private static func filterMenu() -> NSMenu {
        let menu = NSMenu()
        menu.identifier = MenuCard.filters
        menu.minimumWidth = SearchPageMetrics.moreMenuWidth
        return menu
    }

    /// One of Slack's 16 pt glyphs on More's rows.
    private static func moreGlyph(_ glyph: IconOutline) -> NSImage {
        MenuCard.glyphImage(glyph.image(side: SearchPageMetrics.moreGlyphSide))
    }

    /// The More chip while the current results page offers it.
    private var moreFilterAnchor: SearchFilterChip? {
        chips.first { $0.role == .more && !$0.isHidden && $0.isEnabled }
    }

    /// An item of More switching `choice` on or off, checked when `on`.
    private func moreItem(_ words: String, _ choice: MoreChoice, on: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: words, action: #selector(moreChosen(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        item.state = on ? .on : .off
        return item
    }

    /// An item titled `words` opening `submenu`, with Slack's `glyph` before its title.
    private static func submenu(_ words: String, _ submenu: NSMenu, glyph: IconOutline) -> NSMenuItem {
        let item = NSMenuItem(title: words, action: nil, keyEquivalent: "")
        item.submenu = submenu
        item.image = moreGlyph(glyph)
        return item
    }

    /// Pops `menu` up under `chip`.
    private func pop(_ menu: NSMenu, under view: NSView) {
        popMenu(menu, in: view, at: CGPoint(x: 0, y: view.bounds.height + 4))
    }

    /// Pops `menu` up as Slack's menu card with its top-leading corner at `point` of `view`, AppKit's pop-up where no card
    /// can show; `closed` hears it go.
    private func popMenu(
        _ menu: NSMenu, in view: NSView, at point: CGPoint, least: CGFloat = SearchPageMetrics.menuWidth, closed: @escaping () -> Void = {}
    ) {
        if let popsMenu {
            popsMenu(menu, view, point)
            closed()
            return
        }
        let local = view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
        let card = MenuCard.show(menu, from: view, placement: .at(view.convert(local, to: nil)), least: least) { _ in closed() }
        if card == nil {
            menu.popUp(positioning: nil, at: point, in: view)
            closed()
        }
    }

    /// Opens the people or conversations popover under `chip` (S13), writing `modifier` (From's `from:` and In's `in:`
    /// unless More's With… or Mentions… asks for `with:` or `mentions:`), or closes it when it is open there.
    package func openFacet(_ facet: SearchFilterFacet, writing written: SearchModifier? = nil, under chip: NSView) {
        let modifier = written ?? (facet == .people ? .from : .in)
        if popover?.facet == facet, popover?.modifier == modifier {
            dismissFacetByEscape()
            return
        }
        closePopover()
        let shown = SearchFacetPopover(facet: facet, modifier: modifier, avatars: avatars)
        shown.typed = { [weak self, weak shown] text in
            guard let shown else { return }
            self?.offerValues(in: shown, typed: text)
        }
        shown.checked = { [weak self, weak shown] value, on in
            guard let self, let shown, popover === shown, shown.rows.contains(where: { $0.value.value == value }) else { return }
            model.check(modifier, value, on: on)
        }
        shown.cancelled = { [weak self] in _ = self?.dismissFacetByEscape() }
        shown.contentChanged = { [weak self] in self?.positionFacet() }
        document.addSubview(shown)
        popover = shown
        facetOpener = chip
        positionFacet()
        shown.layoutSubtreeIfNeeded()
        FormKit.window(of: shown)?.makeFirstResponder(shown.field)
        offerValues(in: shown, typed: "")
    }

    /// Clears stale actions and accepts only the latest lookup of this instance of the picker.
    private func offerValues(in picker: SearchFacetPopover, typed: String) {
        guard popover === picker else { return }
        facetLookupSequence &+= 1
        let sequence = facetLookupSequence
        picker.showLoading()
        model.offer(picker.facet, typed: typed) { [weak self, weak picker] result in
            guard let self, let picker, popover === picker, sequence == facetLookupSequence else { return }
            switch result {
            case .success(let values): picker.show(values, chosen: Set(model.text.values(of: picker.modifier)))
            case .failure: picker.showFailure()
            }
        }
    }

    /// Uses the actual visible results area and scrolls choices when neither side fits the full card.
    private func positionFacet() {
        guard let picker = popover, let opener = facetOpener else { return }
        let anchor = opener.convert(opener.bounds, to: document)
        let gap = SearchPageMetrics.facetAnchorGap
        let visible = scroll.contentView.documentVisibleRect
        guard !visible.isEmpty else {
            picker.frame.origin = CGPoint(x: anchor.minX, y: anchor.maxY + gap)
            return
        }
        let width = min(SearchFacetPopover.width, visible.width)
        let leading = document.userInterfaceLayoutDirection == .rightToLeft ? anchor.maxX - width : anchor.minX
        let x = min(max(leading, visible.minX), visible.maxX - width)
        let spaceBelow = max(visible.maxY - anchor.maxY - gap, 0)
        let spaceAbove = max(anchor.minY - gap - visible.minY, 0)
        let naturalHeight = picker.height(forWidth: width)
        let below = naturalHeight <= spaceBelow || spaceBelow >= spaceAbove
        let available = below ? spaceBelow : spaceAbove
        let height = min(naturalHeight, available < picker.editorBottom ? visible.height : min(available, visible.height))
        let desiredY = below ? anchor.maxY + gap : anchor.minY - gap - height
        let y = min(max(desiredY, visible.minY), visible.maxY - height)
        let frame = CGRect(x: x, y: y, width: width, height: height)
        if picker.frame != frame { picker.frame = frame }
    }

    /// Adds `view` to the page under the open From or In picker, which stays above everything the page draws while it is
    /// open (V3N-5, V3N-8: cards a checked person searched for were drawn over the picker's rows).
    private func addContent(_ view: NSView) {
        if let popover, popover.isDescendant(of: document) {
            document.addSubview(view, positioned: .below, relativeTo: popover)
        } else {
            document.addSubview(view)
        }
    }

    /// Closes the open popover.
    package func closePopover() {
        popover?.removeFromSuperview()
        popover = nil
        facetOpener = nil
    }

    /// Escape returns only from the picker, keeping the result document and its current query mounted.
    @discardableResult
    package func dismissFacetByEscape() -> Bool {
        guard let popover else { return false }
        let place = scrollOffset
        if let window = FormKit.window(of: popover) {
            let restored = if let chip = facetOpener as? SearchFilterChip {
                chip.restorePopoverFocus(in: window)
            } else if let facetOpener {
                window.makeFirstResponder(facetOpener)
            } else { false }
            if !restored { window.makeFirstResponder(document) }
        }
        closePopover()
        if scrollOffset != place { scrollOffset = place }
        return true
    }

    /// A sort was chosen.
    @objc package func sortChosen(_ sender: NSMenuItem) {
        guard let sort = sender.representedObject as? SearchPageSort else {
            return
        }
        model.choose(sort)
    }

    /// A Date choice of More was chosen.
    @objc package func dateChosen(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? SearchDatePreset else {
            return
        }
        model.choose(preset)
    }

    /// Date › Custom Range… was chosen: the window's sheet asks for the first and the last day, starting on the range
    /// searched now or else the last seven days, and the days chosen are searched.
    @objc package func customRangeChosen(_ sender: NSMenuItem?) {
        chooseCustomRange()
    }

    /// Asks the window's sheet for the days to search (Custom Range…); nothing without the sheet.
    private func chooseCustomRange() {
        guard let chooseDateRange else {
            return
        }
        let calendar = model.calendar
        let today = calendar.startOfDay(for: model.today())
        let initial = model.customRange ?? ((calendar.date(byAdding: .day, value: -6, to: today) ?? today)...today)
        chooseDateRange(initial) { [weak self] days in
            self?.model.choose(from: days.lowerBound, through: days.upperBound)
        }
    }

    /// With… or Mentions… was chosen: the people popover opens under More, writing its modifier.
    @objc package func peopleChosen(_ sender: NSMenuItem) {
        if let modifier = sender.representedObject as? SearchModifier {
            showPeopleFilter(modifier)
        }
    }

    /// Opens the existing people facet for a More menu modifier.
    private func showPeopleFilter(_ modifier: SearchModifier) {
        if let more = moreFilterAnchor {
            openFacet(.people, writing: modifier, under: more)
        }
    }

    /// A filter of More was chosen: switched on or off.
    @objc package func moreChosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? MoreChoice else {
            return
        }
        toggleValue(choice.modifier, value: choice.value)
    }

    /// Toggles the same filter as the selected More menu item.
    private func toggleValue(_ modifier: SearchModifier, value: String) {
        model.check(modifier, value, on: !model.text.holds(modifier, value))
    }

    /// The sort's pop-up was pressed.
    @objc private func sortPressed(_ sender: NSView) {
        let x = document.userInterfaceLayoutDirection == .rightToLeft ? 0 : sender.bounds.width - SearchPageMetrics.menuWidth
        sortButton.opened = true
        popMenu(sortMenu(), in: sender, at: CGPoint(x: x, y: sender.bounds.height + 4)) { [weak self] in
            self?.sortButton.opened = false
        }
    }

    /// Clear Filters.
    @objc private func clearPressed(_ sender: Any?) {
        model.clearFilters()
    }

    /// The edit or next step that can change this empty result.
    private func noResultsHint(partial: Bool) -> String {
        if partial { return L10n.searchPageSearchAgainLater() }
        if model.text.clauses.contains(where: { clause in
            guard case .filter(let modifier, _) = clause.kind else { return false }
            return [.before, .after, .during, .on].contains(modifier)
        }) {
            return L10n.searchPageWidenDates()
        }
        return model.text.hasFilters ? L10n.searchPageRemoveFilterHint() : L10n.searchPageNothingHint()
    }

    /// For a single gap the empty page can name the room before asking for a download.
    private var directHistory: SearchIncompleteConversation? {
        guard loadHistory != nil, !model.text.hasFilters, messageCoverage.incomplete.count == 1,
            let only = messageCoverage.incomplete.first, only.canLoadHistory else { return nil }
        return only
    }

    private var historyNote: SearchCoverageSentence? {
        guard let historyRequest, let room = messageCoverage.incomplete.first(where: { $0.room == historyRequest.room && $0.canLoadHistory }) else { return nil }
        let name = UserText(room.name)
        let text = switch historyRequest.status {
        case .loading: L10n.searchPageLoadingHistory(name: name)
        case .loaded: L10n.searchPageLoadedHistory(name: name)
        case .failed: L10n.searchPageHistoryUnavailable(name: name)
        }
        return SearchCoverageSentence(text: text, link: .showConversations, warns: historyRequest.status == .failed)
    }

    private var canLoadHistory: Bool { historyRequest?.status != .loading && accountConnection == nil }

    @objc private func emptyButtonPressed(_ sender: Any?) {
        if case .failed = model.state {
            model.retry()
        } else if let directHistory {
            requestHistory(directHistory.room)
        } else {
            model.clearFilters()
        }
    }

    /// Pops `menu` up under the note's link `link`, its leading edge at the link's and 4 pt below its last line, as a
    /// pop-up button's menu opens under its button (B-127); under the whole note when the link is not laid out.
    private func popUnderNoteLink(_ menu: NSMenu, link: String) {
        guard let range = note.links.first(where: { $0.link == link })?.range, let line = note.rects(of: range).last else {
            pop(menu, under: note)
            return
        }
        popMenu(menu, in: note, at: CGPoint(x: line.minX, y: line.maxY + 4))
    }

    /// A link of the coverage note.
    private func followNote(_ link: String) {
        if link == Self.noteLink(.tryAgain) {
            model.retry()
        } else if link == Self.noteLink(.showConversations) {
            popUnderNoteLink(incompleteMenu(), link: link)
        }
    }

    /// The menu Show Conversations opens: every incomplete conversation of the coverage note, each opening it (C4).
    package func incompleteMenu() -> NSMenu {
        let reasons = SearchPageWords.coverage(messageCoverage, now: model.now, calendar: model.calendar, locale: locale, connection: accountConnection)
        return SearchCoverageMenu.make(
            messageCoverage.incomplete, reasons: reasons.map(\.text), remedies: undecryptableRemedies, now: model.now, calendar: model.calendar,
            locale: locale, target: self, action: #selector(incompleteChosen(_:)),
            load: loadHistory == nil ? nil : #selector(earlierChosen(_:)), canRequest: canLoadHistory)
    }

    @objc private func earlierChosen(_ sender: NSMenuItem) {
        if let room = sender.representedObject as? RoomId { requestHistory(room) }
    }

    private func requestHistory(_ room: RoomId) {
        guard let loadHistory, canLoadHistory, messageCoverage.incomplete.contains(where: { $0.room == room && $0.canLoadHistory }) else { return }
        historyRequest = (room, .loading)
        refresh()
        tasks.spawn { [weak self] in
            let loaded = await loadHistory(room)
            guard let self else { return }
            historyRequest = (room, loaded ? .loaded : .failed)
            refresh()
        }
    }

    /// A conversation of Show Conversations' menu was chosen.
    @objc package func incompleteChosen(_ sender: NSMenuItem) {
        guard let room = sender.representedObject as? RoomId else {
            return
        }
        openedConversation(room)
    }

    /// Runs the current correction's action while it still belongs to the page being shown.
    @objc private func correctionPressed(_ sender: Any?) {
        guard case .shown(let shown) = model.state, let correction = shown.correction else {
            return
        }
        switch correction {
        case .showingInstead(_, let typed): model.searchInstead(typed, asTyped: true)
        case .didYouMean(_, let suggested): model.searchInstead(suggested, asTyped: false)
        }
    }

    /// The symbol of a kind.
    static func symbol(of kind: SearchResultKind) -> SymbolName {
        switch kind {
        case .messages: .textBubble
        case .files: .doc
        case .conversations: .number
        case .people: .person2
        }
    }

    /// The symbol of a quick toggle.
    static func symbol(of toggle: SearchQuickToggle) -> SymbolName {
        switch toggle {
        case .mentionsMe: .at
        case .hasLink: .link
        case .inThread: .textBubble
        case .lastSevenDays: .calendar
        }
    }

    /// The symbol of a filter chosen through More.
    static func symbol(of modifier: SearchModifier) -> SymbolName {
        switch modifier {
        case .from, .with, .mentions: .personFill
        case .in: .number
        case .before, .after, .on, .during: .calendar
        case .has, .hasmy: .link
        case .is: .textBubble
        case .type: .doc
        }
    }
}

/// A filter More writes.
private final class MoreChoice: NSObject {
    /// The modifier.
    let modifier: SearchModifier
    /// Its value.
    let value: String

    /// A choice of `modifier:value`.
    init(modifier: SearchModifier, value: String) {
        self.modifier = modifier
        self.value = value
    }
}

/// The page's content, laid out top to bottom.
package final class SearchPageDocumentView: SearchResultsDocumentView {
    /// Select All from the list edits the query, even with a message preview open.
    package var selectQuery: () -> Void = {}

    package override func selectAll(_ sender: Any?) {
        selectQuery()
    }

    /// The page resolves the focused document's native commands.
    weak var page: SearchResultsPageController? {
        didSet { bindCommands(to: page) }
    }

    /// Reused cards keep their native views. Expose them in the same order as the rendered results.
    override package func accessibilityChildren() -> [Any]? {
        guard let children = super.accessibilityChildren(), let page, !page.cards.isEmpty else { return super.accessibilityChildren() }
        let exposed = Set(children.compactMap { ($0 as? SearchPageCardView).map(ObjectIdentifier.init) })
        var ordered = page.cards.filter { exposed.contains(ObjectIdentifier($0)) }.makeIterator()
        return children.map { child in
            if child is SearchPageCardView, let card = ordered.next() { return card }
            return child
        }
    }

    /// The number of page layouts, so the idle proof can check that the contents stay still.
    package private(set) var layoutPasses = 0

    /// Records a draw of the shared document during a frame measurement.
    override package func viewWillDraw() {
        super.viewWillDraw()
        SuiteRows.noteDraw("search-results")
    }

    /// Sends the document's native commands to `page`, held weakly.
    private func bindCommands(to page: SearchResultsPageController?) {
        command = { [weak page] command in
            guard let page else { return }
            switch command {
            case .previous: page.step(-1)
            case .next: page.step(1)
            case .commit: page.commitChosen()
            case .cancel:
                if !page.dismissFacetByEscape() { page.escaped() }
            case .background: page.closePopover()
            }
        }
    }

    /// Lays the page out `width` wide and sizes the document to its content. The column centres in the whole pane,
    /// `paneWidth` wide, as Slack's does, whether or not a scroller takes part of it.
    func layoutPage(width: CGFloat, visibleHeight: CGFloat, paneWidth: CGFloat? = nil) {
        guard let page, width > 0 else {
            return
        }
        layoutPasses += 1
        SuiteRows.noteLayout("search-results")
        let column = min(SearchPageMetrics.widest, max(width - 2 * SearchPageMetrics.wideMargin, 1))
        let left = max(min(((paneWidth ?? width) - column) / 2, width - column - SearchPageMetrics.wideMargin), (width - column) / 2)
        let inset: CGFloat = 0
        let lineWidth = column
        let pad = SearchPageMetrics.labelPadding
        // Wrap in reading order and mirror the physical frame of each control together.
        let mirrorsFilters = userInterfaceLayoutDirection == .rightToLeft
        let lineStart = left + inset
        let lineEnd = lineStart + lineWidth
        // Keep Clear Filters out of the chip flow. Adding a room filter should
        // not push the first match down a line or move the remaining controls.
        let clearWidth = page.clearFilters.isHidden ? 0 : min(page.clearFilters.intrinsicContentSize.width, lineWidth * 0.4)
        let reserved = clearWidth == 0 ? 0 : clearWidth + SearchPageMetrics.chipGap
        page.titleLabel.frame = CGRect(x: lineStart - pad, y: SearchPageMetrics.titleTop, width: max(0, lineWidth + pad - reserved), height: 24)
        page.clearFilters.frame = CGRect(x: lineEnd - clearWidth, y: SearchPageMetrics.titleTop, width: clearWidth, height: 24)
        var x = lineStart
        var y = SearchPageMetrics.titleRow + SearchPageMetrics.rowTop
        let place: (CGFloat, CGFloat) -> CGRect = { viewWidth, height in
            // Each width on a half point, so the chips keep Slack's places along the row with crisp edges.
            let fittedWidth = min((viewWidth * 2).rounded() / 2, lineWidth)
            if x > lineStart, x + fittedWidth > lineEnd {
                x = lineStart
                y += SearchPageMetrics.chipHeight + SearchPageMetrics.chipLineGap
            }
            let physicalX = mirrorsFilters ? lineStart + lineEnd - x - fittedWidth : x
            let frame = CGRect(x: physicalX, y: y + (SearchPageMetrics.chipHeight - height) / 2, width: fittedWidth, height: height)
            x += fittedWidth + SearchPageMetrics.chipGap
            return frame
        }
        let pickerSize = page.categoryPicker.intrinsicContentSize
        page.categoryPicker.frame = place(pickerSize.width, pickerSize.height)
        // The divider follows the last available From or In chip.
        let lastPopoverChip = page.chips.last { $0.role == .from || $0.role == .in }
        page.divider.isHidden = true
        let compactFilters = width < SearchPageMetrics.compactFiltersWidth
        for chip in page.chips {
            if case .toggle = chip.role {
                chip.isHidden = compactFilters && !chip.chosen
            } else {
                chip.isHidden = false
            }
        }
        let visibleChips = page.chips.filter { !$0.isHidden }
        for (index, chip) in visibleChips.enumerated() {
            chip.frame = place(chip.intrinsicContentSize.width, SearchPageMetrics.chipHeight)
            if chip === lastPopoverChip, visibleChips.indices.contains(index + 1), case .toggle = visibleChips[index + 1].role {
                let gap = SearchPageMetrics.divider.side
                let nextWidth = min(visibleChips[index + 1].intrinsicContentSize.width, lineWidth)
                let logicalChipEnd = x - SearchPageMetrics.chipGap
                if page.divider.fits(after: logicalChipEnd, before: nextWidth, gap: gap, lineEnd: lineEnd) {
                    x = logicalChipEnd + gap
                    page.divider.frame = place(page.divider.stroke, SearchPageMetrics.divider.height)
                    x += gap - SearchPageMetrics.chipGap
                    page.divider.isHidden = false
                }
            }
        }
        y += SearchPageMetrics.chipHeight
        if !page.olderMentionNote.isHidden {
            y += SearchPageMetrics.noteTop
            page.olderMentionNote.frame = CGRect(x: left + inset - pad, y: y, width: lineWidth + pad, height: SearchPageMetrics.metaLine)
            y += SearchPageMetrics.metaLine
        }
        y += SearchPageMetrics.sortTop
        let sortWidth = page.sortButton.isHidden ? 0 : min(page.sortButton.intrinsicContentSize.width, lineWidth / 2)
        let rowHeight = SearchPageMetrics.sortLine
        page.sortButton.frame = CGRect(x: lineEnd - sortWidth, y: y, width: sortWidth, height: rowHeight)
        let countX = lineStart + (page.spinner.isHidden ? 0 : SearchPageMetrics.countSpinnerSide + SearchPageMetrics.countSpinnerGap)
        if !page.spinner.isHidden {
            let side = SearchPageMetrics.countSpinnerSide
            page.spinner.frame = CGRect(x: lineStart, y: y + (rowHeight - side) / 2, width: side, height: side)
        }
        let countWidth = lineEnd - sortWidth - SearchPageMetrics.chipGap - countX + pad
        page.countLine.frame = CGRect(x: countX - pad, y: y + (rowHeight - 17) / 2, width: max(countWidth, 0), height: 17)
        y += rowHeight
        if !page.note.isHidden {
            page.noteGlyph.frame = CGRect(x: left + inset, y: y + 2, width: 13, height: 14)
            let noteWidth = lineWidth - 19
            let height = min(page.note.height(forWidth: noteWidth), 3 * 16)
            page.note.frame = CGRect(x: left + inset + 19, y: y + 1, width: noteWidth, height: max(height, 16))
            y = page.note.frame.maxY + 2.5
        }
        // The lines under the filters read from the layout's leading edge: right to left, the shield and the spinner
        // stand at the right beside the words they lead, as the filters do (V3N-7: the shield stood 1,200 pt from its
        // sentence).
        if mirrorsFilters {
            for view in [page.titleLabel, page.clearFilters, page.olderMentionNote, page.sortButton, page.spinner, page.countLine, page.noteGlyph, page.note]
            where !view.isHidden {
                view.frame.origin.x = lineStart + lineEnd - view.frame.maxX
            }
        }
        if !page.correctionAction.isHidden {
            y += SearchPageMetrics.firstResultTop
            if !page.correction.isHidden {
                let height = page.correction.height(forWidth: lineWidth)
                page.correction.frame = CGRect(x: left + inset, y: y, width: lineWidth, height: height)
                y += height
            }
            let size = page.correctionAction.intrinsicContentSize
            page.correctionAction.frame = CGRect(x: left + inset, y: y, width: min(size.width, lineWidth), height: size.height)
            y += size.height
            if mirrorsFilters {
                for view in [page.correction, page.correctionAction] where !view.isHidden {
                    view.frame.origin.x = lineStart + lineEnd - view.frame.maxX
                }
            }
        }
        y += SearchPageMetrics.firstResultTop
        let cardX = left
        let cardWidth = column
        let loadingHeight = SkeletonPlaceholderRow.Placement.searchResult.height
        for skeleton in page.skeletons {
            skeleton.frame = CGRect(x: cardX, y: y, width: cardWidth, height: loadingHeight)
            y += loadingHeight + SearchPageMetrics.cardGap
        }
        for card in page.cards {
            let height = page.cardHeight(card, width: cardWidth)
            card.frame = CGRect(x: cardX, y: y, width: cardWidth, height: height)
            card.needsLayout = true
            y += height + SearchPageMetrics.cardGap
        }
        for row in page.rows {
            let height = SearchPageRow.height(of: row)
            row.frame = CGRect(x: left, y: y, width: column, height: height)
            y += height + SearchPageRow.gap(after: row)
        }
        if !page.rankedLine.isHidden {
            y += 4
            page.rankedLine.frame = CGRect(x: left - pad, y: y, width: column + pad, height: 34)
            y += 34
        }
        if !page.emptyTitle.isHidden {
            let minimum = y + SearchPageMetrics.stateGap
            // Slack's empty state stands a fixed way under the sort line, not in the middle of the pane.
            let underSort = page.sortButton.isHidden ? minimum : page.sortButton.frame.minY + SearchPageMetrics.emptyBelowSort
            y = max(minimum, underSort)
            let width = min(SearchPageMetrics.stateColumn, lineWidth)
            let titleHeight: CGFloat
            if page.emptyGlyph.isHidden {
                titleHeight = SearchPageMetrics.stateLine
                page.emptyTitle.frame = CGRect(x: left + (column - width) / 2, y: y, width: width, height: titleHeight)
            } else {
                let mark = SearchPageMetrics.failureMark
                let markSlot = min(width, mark.side + mark.gap)
                let label = page.emptyTitle
                let labelWidth = min(width - markSlot, label.unwrappedWidth + 2 * label.inkInset)
                titleHeight = max(SearchPageMetrics.stateLine, label.height(forColumnWidth: labelWidth))
                let start = left + (column - labelWidth - markSlot) / 2
                let rtl = userInterfaceLayoutDirection == .rightToLeft
                page.emptyGlyph.frame = CGRect(x: rtl ? start + labelWidth + max(markSlot - mark.side, 0) : start,
                                               y: y + mark.top, width: min(markSlot, mark.side), height: mark.side)
                label.frame = CGRect(x: rtl ? start : start + markSlot, y: y, width: labelWidth, height: titleHeight)
            }
            y += titleHeight + SearchPageMetrics.stateGap
            if !page.candidates.isHidden {
                let height = page.candidates.height(forWidth: width)
                page.candidates.frame = CGRect(x: left + (column - width) / 2, y: y, width: width, height: height)
                y += height + 6
            }
            if !page.emptyHint.isHidden {
                let height = page.emptyHint.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
                page.emptyHint.frame = CGRect(x: left + (column - width) / 2, y: y, width: width, height: height)
                y += height
            }
            if !page.emptyButton.isHidden {
                y += SearchPageControlMetrics.emptyActionGap
                let size = page.emptyButton.intrinsicContentSize
                page.emptyButton.frame = CGRect(x: left + (column - size.width) / 2, y: y, width: size.width, height: size.height)
                y += size.height
            }
        }
        y += 24
        page.followMedia()
        let height = max(y, visibleHeight)
        if frame.size != CGSize(width: width, height: height) {
            setFrameSize(CGSize(width: width, height: height))
        }
    }
}

/// C64's indicator shown beside the progress words.
package final class SearchArcSpinner: ProgressArcView {
    /// The results page starts the turn while the indicator is visible and motion is allowed.
    init() {
        super.init(
            side: SearchPageMetrics.countSpinnerSide, animates: false,
            arc: .init(stroke: SearchPageMetrics.countSpinnerStroke, fraction: SearchPageMetrics.countSpinnerFraction, inset: SearchPageMetrics.countSpinnerInset)
        ) { appearance in
            FabricColor.resolved(.spinnerArc, in: DesignAppearance(appearance)).color
        }
    }
}

/// Files use their attachment card. People and conversations use the same
/// identity, highlighting and spoken descriptions as the toolbar suggestions.
enum SearchPageRow {
    enum Key: Hashable {
        case file(EventId)
        case room(RoomId)
        case person(UserId)
    }

    static func key(_ item: SearchResultItem) -> Key? {
        switch item {
        case .message: nil
        case .file(let file): .file(file.event)
        case .conversation(let hit): .room(hit.conversation.room)
        case .person(let hit): .person(hit.user)
        }
    }

    @MainActor
    static func select(_ row: NSView, selected: Bool) {
        row.setAccessibilitySelected(selected)
        (row as? SearchPageFileCard)?.chosen = selected
        (row as? SearchPanelRowView)?.selected = selected
    }

    /// A row for `item`, when it is not a message; a file's date is written for `now` in `style`.
    @MainActor
    static func make(
        _ item: SearchResultItem, now: Date, style: RelativeTimeStyle, labels: [RoomId: RoomListItem.AddressLabel],
        query: String, avatars: (any RoomAvatarImages)?
    ) -> NSView? {
        let suggestion: SearchPanelRow
        switch item {
        case .message: return nil
        case .file(let file):
            let address = labels[file.room]
            let line = [file.sender.name, file.roomName, style.resultTime(of: file.sent, now: now)].joined(separator: " · ")
            let shared = (address.map { $0.compact + " · " } ?? "") + line
            let row = SearchPageFileCard(file: file.file, shared: shared)
            if let address {
                row.toolTip = address.full + " · " + line
                row.setAccessibilityLabel([file.file.name, address.full, line].joined(separator: ", "))
            }
            return row
        case .conversation(let hit):
            suggestion = .conversation(hit.conversation, query: query)
        case .person(let hit):
            suggestion = .person(SearchPerson(user: hit.user, name: hit.name), query: query)
        }
        let row = SearchPanelRowView(suggestion, label: SearchPanelWords.value, avatars: avatars)
        row.useAsResult()
        if case .conversation(let hit) = item, let address = labels[hit.conversation.room] {
            row.show(suggestion, addresses: [hit.conversation.room: .init(full: address.full, text: address.compact)])
            row.toolTip = address.full
            row.setAccessibilityLabel(hit.conversation.name + ", " + address.full)
        }
        return row
    }

    /// The height `row` is laid out at.
    @MainActor
    static func height(of row: NSView) -> CGFloat {
        row is SearchPageFileCard ? SearchPageMetrics.fileRowHeight : SearchPageMetrics.otherRowHeight
    }

    /// The space laid out under `row`.
    @MainActor
    static func gap(after row: NSView) -> CGFloat {
        row is SearchPageFileCard ? SearchPageMetrics.fileRowGap : 0
    }
}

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
package final class SearchResultsPageController: NSViewController {
    /// The page's state.
    package let model: SearchPageModel
    /// Shows a chosen message beside the results (S18).
    package var opened: (SearchMessageResult) -> Void = { _ in }
    /// Makes a message the window's conversation (Return, a double click).
    package var committed: (SearchMessageResult) -> Void = { _ in }
    /// Escape on the page.
    package var escaped: () -> Void = {}
    /// Opens a conversation chosen in the menu of Show Conversations.
    package var openedConversation: (RoomId) -> Void = { _ in }
    /// Pops a menu up under a view: AppKit's pop-up by default, replaced by tests, which cannot run its loop.
    package var popsMenu: (NSMenu, NSView) -> Void = { menu, view in
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: view.bounds.height + 4), in: view)
    }
    /// Told each time a pass of the cards' text layout ended and the page was laid out again (tests count them).
    package var textLaidOut: () -> Void = {}
    /// What the cards draw each message with, as its conversation does (the window's text layout, media and the
    /// people's pictures); none draws each card from its record alone.
    package var messageRows: SearchPageRows? {
        didSet {
            followPhotos()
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
    /// Whether the cards' text is being measured and prepared.
    private var textLayoutRunning = false
    /// The cards' width laid out last.
    private var cardWidth: CGFloat = 0
    /// The clock the 150 ms before skeleton cards is measured on; none shows them at once.
    package var clock: (any InstantClock)?
    /// The locale numbers and dates are written in.
    package var locale = Locale.autoupdatingCurrent
    /// The scroll view.
    package let scroll = NSScrollView()
    /// The page's content.
    package let document = SearchPageDocumentView()
    /// The title.
    package let titleLabel = searchLabel(FabricFont.font(size: 18, weight: .regular, design: .standard))
    /// The sidebar's identity of a conversation filter, including the mark and avatar.
    package var conversationName: (String) -> SearchConversation? = { _ in nil }
    /// The current result kind and the menu of counts for all kinds.
    package let categoryPicker = SearchCategoryPicker(accessibilityName: L10n.searchPageKindSpoken())
    /// The filter row's chips, in order.
    package private(set) var chips: [SearchFilterChip] = []
    /// The divider after In.
    package let divider = SearchFilterDivider()
    /// Clear Filters.
    package let clearFilters = SearchPageLink()
    /// "Sorted by".
    let sortedBy = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard))
    /// The sort's name and chevron, a pop-up button over the sorts.
    package let sortButton = SearchPageLink()
    /// The count line.
    package let countLine = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard))
    /// The spinner before "Searching…".
    let spinner = SearchArcSpinner()
    /// The coverage note's shield.
    let noteGlyph = DecorativeImageView()
    /// The coverage note's spinner while the server is searched.
    let noteSpinner = SearchArcSpinner()
    /// The note beneath the filters when an older result matched by name.
    package let olderMentionNote = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard))
    /// The coverage note.
    package let note = SearchLinkTextView()
    /// The correction line.
    package let correction = SearchLinkTextView()
    /// Runs the original query or the optional suggestion, according to the current results.
    package let correctionAction = ContentLinkButton(title: "", font: FabricFont.font(size: 13.5, weight: .regular, design: .standard), takesFirstClick: false)
    /// The message cards shown, by event.
    package private(set) var cards: [SearchPageCardView] = []
    /// The rows of the other kinds.
    private(set) var rows: [NSView] = []
    /// The skeleton cards while loading.
    package private(set) var skeletons: [SearchPageSkeletonCard] = []
    /// The quiet line after the last result when only the newest matches were ranked.
    package let rankedLine = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard), lines: 2)
    /// The empty state's title and sentence, the error's sentence.
    package let emptyTitle = searchLabel(FabricFont.font(size: 17, weight: .bold, design: .standard))
    /// The empty state's sentence.
    package let emptyHint = searchLabel(FabricFont.font(size: 15, weight: .regular, design: .standard), lines: 3)
    /// The outline `exclamationmark.triangle` before the error's sentence.
    package let emptyGlyph = DecorativeImageView()
    /// An unresolved filter's closest matches, each a link that writes it in the filter's place (S7).
    package let candidates = SearchLinkTextView()
    /// The unresolved filter shown, whose candidates the links name.
    private var unresolvedShown: SearchUnresolvedFilter?
    /// Clear Filters under an empty result, or Try Again under the error.
    package let emptyButton = SearchOutlinedButton()
    /// The chosen card's event.
    package private(set) var chosen: EventId?
    /// The From or In popover, while open.
    package private(set) var popover: SearchFacetPopover?
    /// Whether the skeletons are due: 150 ms after loading began.
    private var skeletonsDue = false
    /// The loading whose skeleton timer runs.
    private var skeletonTimer: ModelTask?
    /// The page's own tasks: the skeleton timer.
    private let tasks = ModelTasks()
    /// The scroll's observation, which asks for the next page near the end.
    private var scrollObservation: NotificationObservation?
    /// Whether the model changed since the page last showed it: the next layout shows it.
    private var isStale = false
    /// The cards built, by event, kept while their results are listed so Show More stays.
    private var built: [EventId: SearchPageCardView] = [:]
    /// This page's account, used for faces while a result draws from its record alone.
    private weak var avatars: (any RoomAvatarImages)?
    /// The display contrast for the filter controls.
    private let displayOptions: DisplayOptionsSource
    /// Redraws mounted controls when the display contrast changes.
    private var displayRegistration: DisplayOptionsRegistration?
    /// Photos of the current query's conversation filters.
    private let conversationPhotos = SearchConversationBadgePhotos()

    /// A page over `model`.
    package init(model: SearchPageModel, avatars: (any RoomAvatarImages)? = nil, displayOptions: DisplayOptionsSource = .shared) {
        self.model = model
        self.avatars = avatars
        self.displayOptions = displayOptions
        super.init(nibName: nil, bundle: nil)
        conversationPhotos.changed = { [weak self] in self?.refreshConversationBadges() }
        displayRegistration = displayOptions.observe { [weak self] options in
            guard let self else { return }
            for chip in chips {
                chip.contrast = options.contrast
            }
        }
    }

    /// Releases the display observation with the page.
    isolated deinit {
        displayRegistration?.cancel()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The scroll view holding the page.
    override package func loadView() {
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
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
        document.page = self
        titleLabel.textColor = FabricColor.color(.bodyText)
        titleLabel.setVoiceOverHeading()
        sortedBy.stringValue = L10n.searchPageSortedBy()
        sortedBy.textColor = FabricColor.color(.metaText)
        sortButton.target = self
        sortButton.action = #selector(sortPressed(_:))
        sortButton.setVoiceOverRole(.popUpButton)
        sortButton.spokenName = L10n.searchPageSortedBy()
        clearFilters.show(L10n.searchPageClearFilters(), size: 13, chevron: false)
        clearFilters.target = self
        clearFilters.action = #selector(clearPressed(_:))
        countLine.textColor = FabricColor.color(.metaText)
        olderMentionNote.textColor = FabricColor.color(.metaText)
        olderMentionNote.stringValue = L10n.searchPageOlderMention()
        olderMentionNote.isHidden = true
        noteGlyph.image = FabricSymbol.image(SymbolUse(.checkmarkShield, 13))
        noteGlyph.contentTintColor = FabricColor.color(.metaText)
        note.followed = { [weak self] link in self?.followNote(link) }
        correction.setVoiceOverElement(true)
        correction.setAccessibilityRole(.staticText)
        correctionAction.target = self
        correctionAction.action = #selector(correctionPressed(_:))
        emptyTitle.textColor = FabricColor.color(.nameText)
        emptyTitle.alignment = .center
        emptyHint.textColor = FabricColor.color(.bodyText)
        emptyHint.alignment = .center
        emptyButton.target = self
        emptyButton.action = #selector(emptyButtonPressed(_:))
        emptyGlyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13))
        emptyGlyph.contentTintColor = FabricColor.color(.metaText)
        candidates.followed = { [weak self] link in self?.followCandidate(link) }
        rankedLine.textColor = FabricColor.color(.metaText)
        for view in [
            rankedLine, titleLabel, categoryPicker, divider, clearFilters, sortedBy, sortButton, spinner, countLine,
            olderMentionNote, noteGlyph, noteSpinner, note, correction, correctionAction, emptyTitle, emptyHint, emptyButton,
            emptyGlyph, candidates,
        ] as [NSView] {
            document.addSubview(view)
        }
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

    /// Lays out the cards, keeping a visible choice in view if the cards above it change height.
    private func relayout() {
        let visible = scroll.contentView.documentVisibleRect
        let selected = cards.first { $0.chosen && !$0.frame.isEmpty && visible.contains($0.frame) }
        document.layoutPage(width: scroll.contentSize.width, visibleHeight: scroll.contentSize.height)
        if let selected {
            reveal(selected)
        }
    }

    // MARK: Following the model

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

    /// Shows what the model holds.
    package func refresh() {
        let text = model.text
        let state = model.state
        let kind = model.kind
        showCategories(state, selected: kind)
        buildChips(text: text, kind: kind, names: model.names)
        refreshConversationBadges()
        // A menu only while the engine answering honours more than one order (the owner's report of 2026-11-18).
        let offered = model.sorts
        sortButton.show(SearchPageWords.sort(model.sort), size: 12.5, chevron: offered.count > 1)
        sortButton.isEnabled = offered.count > 1
        sortButton.setVoiceOverValue(SearchPageWords.sort(model.sort))
        let showsSort = kind == .messages || kind == .files
        sortedBy.isHidden = !showsSort
        sortButton.isHidden = !showsSort
        switch state {
        case .loading, .idle:
            countLine.stringValue = L10n.searchPageSearching()
            spinner.isHidden = false
        case .shown(let shown):
            countLine.stringValue = SearchPageWords.count(shown.resultCount, locale: locale)
            spinner.isHidden = true
            announceCount(of: shown)
        case .failed:
            countLine.stringValue = ""
            spinner.isHidden = true
        }
        if case .shown(let shown) = state {
            olderMentionNote.isHidden = !shown.olderMention
        } else {
            olderMentionNote.isHidden = true
        }
        refreshNote(state: state)
        refreshCorrection(state: state)
        refreshList(state: state, kind: kind)
        followItems(model.items)
        relayout()
    }

    /// Redraws the title and its In chip from the current query, including when a picture arrives.
    private func refreshConversationBadges() {
        let text = model.text
        let title = SearchConversationQuery(text.text, conversation: conversationName, inlineIcons: true)
        conversationPhotos.follow(title.badges, from: avatars)
        let attributed = NSMutableAttributedString(attributedString: Self.title(title.shown))
        let range = (attributed.string as NSString).range(of: title.shown, options: .backwards)
        if range.location != NSNotFound {
            for badge in title.badges {
                badge.attach(
                    to: attributed, at: range.location, font: FabricFont.font(size: 18, weight: .bold, design: .standard),
                    photo: conversationPhotos.image(for: badge.photo))
            }
        }
        titleLabel.attributedStringValue = attributed
        titleLabel.setVoiceOverLabel(Self.title(SearchConversationQuery(text.text, conversation: conversationName).shown).string)
        let places = text.values(of: .in)
        let place = places.count == 1 ? places.first.flatMap(conversationName) : nil
        chips.first { $0.role == .in }?.showConversation(place, photo: conversationPhotos.image(for: place?.photo))
    }

    /// "Results for:" in 18 pt Regular, a space, the whole query in 18 pt Bold.
    static func title(_ query: String) -> NSAttributedString {
        let words = L10n.searchResultsTitle(query: UserText(query))
        let result = NSMutableAttributedString(
            string: words, attributes: [.font: FabricFont.font(size: 18, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.bodyText)])
        let range = (words as NSString).range(of: query, options: .backwards)
        if range.location != NSNotFound {
            result.addAttribute(.font, value: FabricFont.font(size: 18, weight: .bold, design: .standard), range: range)
        }
        return result
    }

    /// Shows the selected category and updates each menu item's count for the current query.
    private func showCategories(_ state: SearchPageState, selected: SearchResultKind) {
        let counts: [SearchResultKind: SearchCount] =
            switch state {
            case .shown(let shown): shown.counts.merging([shown.request.kind: shown.resultCount]) { known, _ in known }
            case .loading(_, let known): known
            case .idle, .failed: [:]
            }
        let kinds = SearchResultKind.allCases
        guard let index = kinds.firstIndex(of: selected) else { return }
        let choices = kinds.map { kind in
            SearchCategoryChoice(
                name: SearchPageWords.kind(kind), menuTitle: SearchPageWords.category(kind, count: counts[kind], locale: locale))
        }
        let symbol = FabricSymbol.image(SymbolUse(Self.symbol(of: selected), SearchPageMetrics.chipSymbolSide))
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
                wanted.append((.in, mark, SearchPageWords.in(names), !places.isEmpty, L10n.searchPageIn()))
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
                document.addSubview(chip)
                return chip
            }
        } else {
            for (chip, want) in zip(chips, wanted) {
                chip.show(words: want.2, chosen: want.3, symbol: want.1)
            }
        }
        divider.isHidden = !filtering || honoured.toggles.isEmpty || honoured.facets.isEmpty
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

    /// The coverage note: the facts given to the page and the page's ranking bound, 3.6.3's words.
    private func refreshNote(state: SearchPageState) {
        let sentences = SearchPageWords.coverage(model.coverage, now: model.now, calendar: model.calendar, locale: locale)
        let shows = !sentences.isEmpty
        note.isHidden = !shows
        noteGlyph.isHidden = !shows || sentences.contains(where: \.spinner)
        noteSpinner.isHidden = !shows || !sentences.contains(where: \.spinner)
        guard shows else {
            return
        }
        let text = NSMutableAttributedString()
        var links: [SearchTextLink] = []
        let meta: [NSAttributedString.Key: Any] = [.font: FabricFont.font(size: 12.5, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.metaText)]
        for (index, sentence) in sentences.enumerated() {
            text.append(NSAttributedString(string: (index > 0 ? " " : "") + sentence.text, attributes: meta))
            if let link = sentence.link {
                text.append(NSAttributedString(string: " ", attributes: meta))
                links.append(SearchTextLink(range: NSRange(location: text.length, length: (link.words as NSString).length), link: Self.noteLink(link)))
                text.append(
                    NSAttributedString(
                        string: link.words,
                        attributes: [
                            .font: FabricFont.font(size: 12.5, weight: .semibold, design: .standard), .foregroundColor: FabricColor.color(.link),
                            .link: Self.noteLink(link),
                        ]))
            }
        }
        note.show(text, links: links)
        note.setAccessibilityElement(true)
        note.setAccessibilityRole(.staticText)
        note.setAccessibilityLabel(text.string)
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

    /// The results of `state`: cards, rows, skeletons, an empty state or the error.
    private func refreshList(state: SearchPageState, kind: SearchResultKind) {
        var items: [SearchResultItem] = []
        var empty: (title: String, hint: String, button: String?)?
        var unresolvedNow: SearchUnresolvedFilter?
        var loading = false
        switch state {
        case .idle:
            break
        case .loading:
            loading = true
            startSkeletonTimer()
        case .shown(let shown):
            stopSkeletonTimer()
            items = shown.items
            if let unresolved = shown.page.unresolved.first {
                empty = (Self.unresolved(unresolved), "", nil)
                unresolvedNow = unresolved
            } else if items.isEmpty {
                let downloading = model.coverage.downloading != nil
                empty = (
                    downloading ? L10n.searchPageNothingYet() : L10n.searchPageNothing(),
                    downloading ? L10n.searchPageNothingYetHint() : L10n.searchPageNothingHint(),
                    model.text.hasFilters ? L10n.searchPageClearFilters() : nil
                )
            }
        case .failed:
            stopSkeletonTimer()
            empty = (L10n.searchPageUnavailable(), "", L10n.searchTryAgain())
        }
        let showSkeletons = loading && (skeletonsDue || clock == nil)
        if showSkeletons != !skeletons.isEmpty {
            skeletons.forEach { $0.removeFromSuperview() }
            skeletons = showSkeletons ? (0..<3).map { _ in SearchPageSkeletonCard() } : []
            skeletons.forEach(document.addSubview)
        }
        emptyTitle.isHidden = empty == nil
        emptyHint.isHidden = empty?.hint.isEmpty ?? true
        emptyButton.isHidden = empty?.button == nil
        let failed = if case .failed = state { true } else { false }
        emptyGlyph.isHidden = !failed
        unresolvedShown = unresolvedNow
        candidates.isHidden = unresolvedNow?.candidates.isEmpty ?? true
        if let unresolvedNow, !unresolvedNow.candidates.isEmpty {
            showCandidates(of: unresolvedNow)
        }
        if let empty {
            emptyTitle.stringValue = empty.title
            emptyHint.stringValue = empty.hint
            emptyButton.title = empty.button ?? ""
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
        let shownEvents = results.map(\.record.event)
        if cards.map(\.result.record.event) != shownEvents || cards.map(\.result) != results {
            cards.forEach { $0.removeFromSuperview() }
            let now = model.now
            let formatter = TimeFormatter(calendar: model.calendar, locale: locale)
            let style = RelativeTimeStyle(formatter: formatter)
            var kept: [EventId: SearchPageCardView] = [:]
            cards = results.map { result in
                let card = built[result.record.event].flatMap { $0.result == result ? $0 : nil }
                    ?? SearchPageCardView(result: result, now: now, style: style, formatter: formatter, locale: locale)
                card.showPeople(from: avatars)
                card.grew = { [weak self] in self?.relayout() }
                card.clicked = { [weak self, weak card] clicks in
                    guard let self, let card else {
                        return
                    }
                    self.choose(card.result.record.event)
                    if clicks > 1 {
                        self.committed(card.result)
                    }
                }
                card.chosen = result.record.event == chosen
                kept[result.record.event] = card
                document.addSubview(card)
                return card
            }
            built = kept
        }
        let line: String? = if case .shown(let shown) = state, !items.isEmpty { SearchPageWords.rankedLine(shown.page.ranked, locale: locale) } else { nil }
        rankedLine.isHidden = line == nil
        rankedLine.stringValue = line ?? ""
        rows.forEach { $0.removeFromSuperview() }
        rows = items.compactMap { item in SearchPageRow.make(item) }
        rows.forEach(document.addSubview)
        _ = kind
    }

    // MARK: Drawing messages as their conversations do

    /// The read items: their cards can describe them immediately, then their text and pictures are prepared for display.
    private func followItems(_ items: [EventId: TimelineItem]) {
        guard let messageRows, !items.isEmpty else {
            return
        }
        let shown = cards.compactMap { items[$0.result.record.event] }
        // A pill names the person as the conversation does: the senders' member names are learned before the text is
        // laid out, as a shown conversation teaches them (`TimelineViewController.senderNames(in:)`).
        messageRows.textLayout.names.learn(people: TimelineViewController.senderNames(in: shown))
        let context = messageRows.context
        for card in cards {
            let event = card.result.record.event
            if let item = items[event] {
                card.describe(item, in: context)
            }
            messageRows.textLayout.names.learn(people: model.mentionedNames(of: event))
        }
        messageRows.people?.want(TimelinePeoplePhotos.wanted(by: shown, intro: .unknown))
        startTextLayout()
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
        let items = model.items
        var byTimeline: [TimelineKey: [TimelineItem]] = [:]
        for card in cards {
            if let item = items[card.result.record.event] {
                byTimeline[messageRows.layoutTimeline(of: card.result.record.room), default: []].append(item)
            }
        }
        let layout = messageRows.textLayout
        let work = byTimeline.map { key, items in
            (key, layout.unmeasured(items, in: key, width: width).filter { !done.contains($0.key) },
             layout.unprepared(items, in: key, width: width).filter { !done.contains($0.key) })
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

    /// Lays `card` out `width` wide: its message drawn by the timeline's row once its item is read and its text
    /// measured, three lines unless Show More grew it; the card's own drawing of the record before.
    func cardHeight(_ card: SearchPageCardView, width: CGFloat) -> CGFloat {
        cardWidth = width
        let event = card.result.record.event
        guard let messageRows, let item = model.items[event], let layoutWidth = rowLayoutWidth else {
            card.showRow(nil, height: 0, cut: false, marks: [])
            return card.height(forWidth: width)
        }
        let key = messageRows.layoutTimeline(of: card.result.record.room)
        let full = messageRows.textLayout.preparedText(of: item, in: key, width: layoutWidth)
        guard let measured = full?.size.height ?? messageRows.textLayout.textHeight(of: item, in: key, width: layoutWidth) else {
            card.showRow(nil, height: 0, cut: false, marks: [])
            return card.height(forWidth: width)
        }
        let shown = card.whole ? full : full?.limited(toLines: SearchPageMetrics.bodyLines)
        let marks = Self.markedWords(of: card.result)
        if let full, let shown, Self.firstMarkFolded(in: full, shown: shown, marks: marks) {
            // The match lies past the lines a folded card shows: the card's own excerpt shows the lines around it, as
            // Slack's result does, until Show More opens the whole message (the owner's report 10 of 2026-11-22).
            card.showRow(nil, height: 0, cut: false, marks: [])
            return card.height(forWidth: width)
        }
        let textHeight = shown?.size.height ?? measured
        let cut = (full?.size.height ?? 0) > textHeight + 0.5
        let handler = rowHandlers[event] ?? SearchPageRowHandler(
            timeline: messageRows.timeline(of: card.result.record.room), opens: { [weak self] target, timeline in self?.opensRegion(target, timeline) },
            retry: { item in messageRows.media.retry(item.id) })
        rowHandlers[event] = handler
        let rowHeight = TimelineRowMetrics.height(of: item, textHeight: textHeight, textWidth: CGFloat(layoutWidth.points), locale: messageRows.locale)
        let configuration = TimelineRowConfiguration(
            item: item, prepared: shown, textHeight: textHeight, image: messageRows.media.image(for: item.id), context: messageRows.context, handler: handler,
            photos: messageRows.people?.images ?? [:])
        card.showRow(configuration, height: rowHeight, cut: cut, marks: marks)
        return card.height(forWidth: width)
    }

    /// Whether the first of `marks` in `full` starts past the lines `shown` keeps: a folded card would show none of them.
    static func firstMarkFolded(in full: PreparedText, shown: PreparedText, marks: [String]) -> Bool {
        let string = full.attributedString.string
        guard shown.lines.count < full.lines.count, let shownEnd = shown.lines.last?.range.upperBound.utf16Offset else {
            return false
        }
        let starts = SearchSuggestionRules.matchedRanges(in: string, query: marks.joined(separator: " ")).map { NSRange($0, in: string).location }
        guard let first = starts.min() else {
            return false
        }
        return first >= shownEnd
    }

    /// The words a result's row marks: its matched spans as the message has them.
    static func markedWords(of result: SearchMessageResult) -> [String] {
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

    /// The media of the cards' rows follow where they are on the page.
    func followMedia() {
        guard let messageRows else {
            return
        }
        let frames = cards.compactMap { card in model.items[card.result.record.event].map { RowFrame(item: $0, rect: card.frame) } }
        messageRows.media.viewportChanged(frames: frames, viewport: document.visibleRect)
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
        let text = NSMutableAttributedString()
        var links: [SearchTextLink] = []
        for (index, candidate) in filter.candidates.enumerated() {
            if index > 0 {
                text.append(NSAttributedString(string: " · ", attributes: plain))
            }
            var link = plain
            link[.foregroundColor] = FabricColor.color(.link)
            link[.link] = Self.candidateLink(index)
            links.append(SearchTextLink(range: NSRange(location: text.length, length: (candidate.name as NSString).length), link: Self.candidateLink(index)))
            text.append(NSAttributedString(string: candidate.name, attributes: link))
        }
        candidates.show(text, links: links)
        candidates.setAccessibilityElement(true)
        candidates.setAccessibilityRole(.group)
        candidates.setAccessibilityLabel(text.string)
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

    /// Starts the 150 ms before skeleton cards (3.6.6).
    private func startSkeletonTimer() {
        guard skeletonTimer == nil, let clock else {
            return
        }
        skeletonsDue = false
        let due = clock.now().advanced(by: .milliseconds(150))
        skeletonTimer = tasks.spawnCancellable { [weak self] in
            do {
                try await clock.sleep(until: due)
            } catch {
                return
            }
            self?.skeletonsDue = true
            self?.refresh()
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

    /// Stops the skeleton timer: the page answered.
    private func stopSkeletonTimer() {
        skeletonTimer?.cancel()
        skeletonTimer = nil
        skeletonsDue = false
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
        dispatcher.register(SearchCallFileShortcuts.openSearchResult, isInScope: isCurrent, isEnabled: { [weak self] in self?.chosen != nil },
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
                            isEnabled: { [weak self] in self?.selectedExcerptButton != nil },
                            perform: { [weak self] in self?.selectedExcerptButton?.performClick(nil) })
        dispatcher.register(SearchCallFileShortcuts.removeFocusedFilter, isInScope: isCurrent,
                            isEnabled: { [weak self] in self?.focusedRemovableFilter != nil }, perform: { [weak self] in
            guard let self, let chip = focusedRemovableFilter else { return }
            model.remove(chip)
        })
        dispatcher.register(SearchCallFileShortcuts.closeSearchFacet, isInScope: isCurrent,
                            isEnabled: { [weak self] in self?.popover != nil }, perform: { [weak self] in self?.closePopover() })
    }

    /// The selected card's existing Show More button, if shown.
    private var selectedExcerptButton: SearchPageLink? {
        guard let chosen, let link = cards.first(where: { $0.result.record.event == chosen })?.rowShowMore,
              !link.isHiddenOrHasHiddenAncestor, link.isEnabled else { return nil }
        return link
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

    /// Chooses the card of `event` and shows it beside the results (S18).
    package func choose(_ event: EventId) {
        guard let card = cards.first(where: { $0.result.record.event == event }) else {
            return
        }
        select(event)
        opened(card.result)
        FormKit.window(of: view)?.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        reveal(card)
    }

    /// Selects the event now or when its card comes into view. Navigation belongs to the caller.
    package func select(_ event: EventId?) {
        chosen = event
        for card in cards {
            card.chosen = card.result.record.event == event
        }
    }

    /// Moves the clip immediately using the laid-out frame. For a card taller than the viewport, shows its beginning.
    private func reveal(_ card: SearchPageCardView) {
        let visible = scroll.contentView.documentVisibleRect
        let frame = card.frame
        guard visible.height > 0, !frame.isEmpty, !visible.contains(frame) else {
            return
        }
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

    /// Chooses and announces the next (`step` 1) or previous (-1) card. Find wraps around the listed results.
    package func step(_ step: Int, wrapping: Bool = false) {
        guard !cards.isEmpty else {
            return
        }
        var index = cards.firstIndex { $0.result.record.event == chosen }.map { $0 + step } ?? (step > 0 ? 0 : cards.count - 1)
        if wrapping, !cards.indices.contains(index) {
            index = step > 0 ? 0 : cards.count - 1
        }
        guard cards.indices.contains(index) else {
            return
        }
        let card = cards[index]
        choose(card.result.record.event)
        if case .running = screenReader?.state {
            poster?.announce(card.spoken, priority: .medium, from: card)
        }
    }

    /// Opens the chosen card's message as the window's conversation (Return).
    package func commitChosen() {
        guard let card = cards.first(where: { $0.result.record.event == chosen }) else {
            return
        }
        committed(card.result)
    }

    /// The page scrolled: near the end, the next page is asked for.
    private func scrolled() {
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
        case .more: pop(moreMenu(), under: sender)
        case .chosen(let modifier): model.remove(modifier)
        }
    }

    /// The sort menu: Most Relevant (default), Newest, Oldest.
    package func sortMenu() -> NSMenu {
        let menu = NSMenu()
        for sort in model.sorts {
            let item = NSMenuItem(title: SearchPageWords.sort(sort), action: #selector(sortChosen(_:)), keyEquivalent: "")
            if let command = SearchCallFileShortcuts.searchSorts.first(where: { $0.1 == sort })?.0 {
                ShortcutBindings.shared.showKey(for: command, in: item)
            }
            item.target = self
            item.representedObject = sort
            item.state = sort == model.sort ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// More's menu (DESIGN.md 3.6.8.3 item 5), each item checked when its filter is on: Date (Any Time, Today,
    /// Yesterday, Last 30 Days, This Year), Has (each one ANDed), With… and Mentions… (the people popover, writing
    /// `with:` and `mentions:`), Type while Files is chosen (any one of those checked), and Direct Messages Only.
    package func moreMenu() -> NSMenu {
        let menu = NSMenu()
        let text = model.text
        let dates = NSMenu()
        let preset = model.datePreset
        for (command, choice) in SearchCallFileShortcuts.searchResultDates {
            let item = NSMenuItem(title: ShortcutCatalog.title(command), action: #selector(dateChosen(_:)), keyEquivalent: "")
            ShortcutBindings.shared.showKey(for: command, in: item)
            item.target = self
            item.representedObject = choice
            item.state = preset == choice ? .on : .off
            dates.addItem(item)
        }
        menu.addItem(Self.submenu(L10n.searchPageMoreDate(), dates))
        let holds = NSMenu()
        let link = moreItem(L10n.searchPageMoreHasLink(), MoreChoice(modifier: .has, value: "link"), on: text.holds(.has, "link"))
        if let command = SearchCallFileShortcuts.searchResultChips.first(where: { $0.1 == .toggle(.hasLink) })?.0 {
            ShortcutBindings.shared.showKey(for: command, in: link)
        }
        holds.addItem(link)
        let types = NSMenu()
        var direct: NSMenuItem?
        for (command, modifier, value) in SearchCallFileShortcuts.searchResultMoreChoices {
            let choice = MoreChoice(modifier: modifier, value: value)
            let item = moreItem(ShortcutCatalog.title(command), choice, on: text.holds(modifier, value))
            ShortcutBindings.shared.showKey(for: command, in: item)
            switch modifier {
            case .has: holds.addItem(item)
            case .type: types.addItem(item)
            case .is: direct = item
            default: break
            }
        }
        menu.addItem(Self.submenu(L10n.searchPageMoreHas(), holds))
        for (command, modifier) in SearchCallFileShortcuts.searchResultPeopleFilters {
            let item = NSMenuItem(title: ShortcutCatalog.title(command), action: #selector(peopleChosen(_:)), keyEquivalent: "")
            ShortcutBindings.shared.showKey(for: command, in: item)
            item.target = self
            item.representedObject = modifier
            item.state = text.values(of: modifier).isEmpty ? .off : .on
            menu.addItem(item)
        }
        if model.kind == .files {
            menu.addItem(Self.submenu(L10n.searchPageMoreType(), types))
        }
        if let direct {
            menu.addItem(direct)
        }
        return menu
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

    /// An item titled `words` opening `submenu`.
    private static func submenu(_ words: String, _ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: words, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    /// Pops `menu` up under `chip`.
    private func pop(_ menu: NSMenu, under view: NSView) {
        popsMenu(menu, view)
    }

    /// Opens the people or conversations popover under `chip` (S13), writing `modifier` (From's `from:` and In's `in:`
    /// unless More's With… or Mentions… asks for `with:` or `mentions:`), or closes it when it is open there.
    package func openFacet(_ facet: SearchFilterFacet, writing written: SearchModifier? = nil, under chip: NSView) {
        let modifier = written ?? (facet == .people ? .from : .in)
        let wasOpen = popover.map { ($0.facet, $0.modifier) }
        closePopover()
        guard wasOpen?.0 != facet || wasOpen?.1 != modifier else {
            return
        }
        let shown = SearchFacetPopover(facet: facet, modifier: modifier, avatars: avatars)
        shown.typed = { [weak self, weak shown] text in
            guard let self, let shown else {
                return
            }
            self.model.offer(facet, typed: text) { [weak shown, weak self] values in
                shown?.show(values, chosen: Set(self?.model.text.values(of: modifier) ?? []))
            }
        }
        shown.checked = { [weak self] value, on in
            self?.model.check(modifier, value, on: on)
        }
        shown.frame.origin = CGPoint(x: chip.frame.minX, y: chip.frame.maxY + 4)
        document.addSubview(shown)
        popover = shown
        model.offer(facet, typed: "") { [weak shown, weak self] values in
            shown?.show(values, chosen: Set(self?.model.text.values(of: modifier) ?? []))
        }
    }

    /// Closes the open popover.
    package func closePopover() {
        popover?.removeFromSuperview()
        popover = nil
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
        pop(sortMenu(), under: sender)
    }

    /// Clear Filters.
    @objc private func clearPressed(_ sender: Any?) {
        model.clearFilters()
    }

    /// The empty state's button: Clear Filters, or Try Again under the error.
    @objc private func emptyButtonPressed(_ sender: Any?) {
        if case .failed = model.state {
            model.retry()
        } else {
            model.clearFilters()
        }
    }

    /// A link of the coverage note.
    private func followNote(_ link: String) {
        if link == Self.noteLink(.tryAgain) {
            model.retry()
        } else if link == Self.noteLink(.showConversations) {
            pop(incompleteMenu(), under: note)
        }
    }

    /// The menu Show Conversations opens: every incomplete conversation of the coverage note, each opening it (C4).
    package func incompleteMenu() -> NSMenu {
        SearchCoverageMenu.make(
            model.coverage.incomplete, now: model.now, calendar: model.calendar, locale: locale, target: self, action: #selector(incompleteChosen(_:)))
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
package final class SearchPageDocumentView: NSView {
    /// The page.
    weak var page: SearchResultsPageController?
    /// How many times the page was laid out: at rest it does not grow (tests count redraws with it).
    package private(set) var layoutPasses = 0

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Records the document's AppKit draw pass during a suite frame recording.
    override package func viewWillDraw() {
        super.viewWillDraw()
        SuiteRows.noteDraw("search-results")
    }

    /// The list takes the keyboard: arrows, Return, Escape (S20).
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// The click that only brings Fabric forward does nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// ↑ and ↓ choose; Return opens; Escape closes.
    override package func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    /// ↓ chooses the next card.
    override package func moveDown(_ sender: Any?) {
        page?.step(1)
    }

    /// ↑ chooses the previous card.
    override package func moveUp(_ sender: Any?) {
        page?.step(-1)
    }

    /// Return opens the chosen card's message.
    override package func insertNewline(_ sender: Any?) {
        page?.commitChosen()
    }

    /// Escape closes an open popover, else the results.
    override package func cancelOperation(_ sender: Any?) {
        if page?.popover != nil {
            page?.closePopover()
        } else {
            page?.escaped()
        }
    }

    /// A click on the page outside an open popover closes it.
    override package func mouseDown(with event: NSEvent) {
        page?.closePopover()
    }

    /// Lays the page out `width` wide and sizes the document to its content.
    func layoutPage(width: CGFloat, visibleHeight: CGFloat) {
        guard let page, width > 0 else {
            return
        }
        layoutPasses += 1
        SuiteRows.noteLayout("search-results")
        // One centred column at most 1,180 wide with at least 24 each side; everything shares its edges (`search/022`).
        let column = max(min(width - 2 * SearchPageMetrics.wideMargin, SearchPageMetrics.widest), 1)
        let left = ((width - column) / 2).rounded()
        let inset: CGFloat = 0
        let lineWidth = column
        page.titleLabel.frame = CGRect(x: left + inset, y: (SearchPageMetrics.titleRow - 24) / 2, width: lineWidth, height: 24)
        // The category menu starts the filter row, which wraps with the available width.
        var x = left + inset
        var y = SearchPageMetrics.titleRow + SearchPageMetrics.rowTop
        let place: (CGFloat, CGFloat) -> CGRect = { viewWidth, height in
            let fittedWidth = min(viewWidth, lineWidth)
            if x > left + inset, x + fittedWidth > left + inset + lineWidth {
                x = left + inset
                y += SearchPageMetrics.chipHeight + SearchPageMetrics.chipLineGap
            }
            let frame = CGRect(x: x, y: y + (SearchPageMetrics.chipHeight - height) / 2, width: fittedWidth, height: height)
            x += fittedWidth + SearchPageMetrics.chipGap
            return frame
        }
        let pickerSize = page.categoryPicker.intrinsicContentSize
        page.categoryPicker.frame = place(pickerSize.width, pickerSize.height)
        // The divider follows the last available From or In chip.
        let lastPopoverChip = page.chips.last { $0.role == .from || $0.role == .in }
        for chip in page.chips {
            chip.frame = place(chip.intrinsicContentSize.width, SearchPageMetrics.chipHeight)
            if chip === lastPopoverChip, !page.divider.isHidden {
                x += SearchPageMetrics.divider.side - SearchPageMetrics.chipGap
                page.divider.frame = place(1, SearchPageMetrics.divider.height)
                x += SearchPageMetrics.divider.side - SearchPageMetrics.chipGap
            }
        }
        if !page.clearFilters.isHidden {
            page.clearFilters.frame = place(page.clearFilters.intrinsicContentSize.width, SearchPageMetrics.clearHeight)
        }
        y += SearchPageMetrics.chipHeight
        if !page.olderMentionNote.isHidden {
            y += SearchPageMetrics.noteTop
            page.olderMentionNote.frame = CGRect(x: left + inset, y: y, width: lineWidth, height: SearchPageMetrics.metaLine)
            y += SearchPageMetrics.metaLine
        }
        y += SearchPageMetrics.sortTop
        let countX = left + inset + (page.spinner.isHidden ? 0 : SearchPageMetrics.countSpinnerSide + SearchPageMetrics.countSpinnerGap)
        let countEnd = left + inset + lineWidth
        if !page.sortButton.isHidden {
            page.sortedBy.sizeToFit()
            let labelWidth = min(ceil(page.sortedBy.frame.width), lineWidth)
            let sortX = left + inset + labelWidth + SearchPageMetrics.sortLabelGap
            let sortWidth = min(page.sortButton.intrinsicContentSize.width, max(countEnd - sortX, 0))
            page.sortedBy.frame = CGRect(x: left + inset, y: y, width: labelWidth, height: SearchPageMetrics.metaLine)
            page.sortButton.frame = CGRect(x: sortX, y: y, width: sortWidth, height: SearchPageMetrics.metaLine)
            y += SearchPageMetrics.metaLine + SearchPageMetrics.countTop
        }
        if !page.spinner.isHidden {
            let side = SearchPageMetrics.countSpinnerSide
            page.spinner.frame = CGRect(x: left + inset, y: y + (SearchPageMetrics.metaLine - side) / 2, width: side, height: side)
        }
        page.countLine.frame = CGRect(x: countX, y: y, width: max(countEnd - countX, 0), height: SearchPageMetrics.metaLine)
        y += SearchPageMetrics.metaLine
        if !page.note.isHidden {
            y += SearchPageMetrics.noteTop
            let glyph: NSView = page.noteGlyph.isHidden ? page.noteSpinner : page.noteGlyph
            glyph.frame = CGRect(x: left + inset, y: y + 1, width: 13, height: 14)
            let noteWidth = lineWidth - 19
            let height = min(page.note.height(forWidth: noteWidth), 3 * 16)
            page.note.frame = CGRect(x: left + inset + 19, y: y, width: noteWidth, height: max(height, 16))
            y = page.note.frame.maxY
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
        }
        y += SearchPageMetrics.firstResultTop
        let cardX = left
        let cardWidth = column
        for skeleton in page.skeletons {
            skeleton.frame = CGRect(x: cardX, y: y, width: cardWidth, height: SearchPageSkeletonCard.height)
            y += SearchPageSkeletonCard.height + SearchPageMetrics.cardGap
        }
        for card in page.cards {
            let height = page.cardHeight(card, width: cardWidth)
            card.frame = CGRect(x: cardX, y: y, width: cardWidth, height: height)
            card.needsLayout = true
            y += height + SearchPageMetrics.cardGap
        }
        for row in page.rows {
            row.frame = CGRect(x: left, y: y, width: column, height: 46)
            y += 46
        }
        if !page.rankedLine.isHidden {
            y += 4
            page.rankedLine.frame = CGRect(x: left, y: y, width: column, height: 34)
            y += 34
        }
        if !page.emptyTitle.isHidden {
            y += 48 - SearchPageMetrics.firstResultTop
            let width = min(460, lineWidth)
            page.emptyTitle.frame = CGRect(x: left + (column - width) / 2, y: y, width: width, height: 24)
            if !page.emptyGlyph.isHidden {
                // The triangle sits before the sentence, the pair centred.
                let words = ceil(page.emptyTitle.attributedStringValue.size().width)
                let start = left + (column - words - 19) / 2
                page.emptyGlyph.frame = CGRect(x: start, y: y + 4, width: 14, height: 14)
                page.emptyTitle.frame = CGRect(x: start + 19, y: y, width: words + 4, height: 24)
            }
            y += 30
            if !page.candidates.isHidden {
                let height = page.candidates.height(forWidth: width)
                page.candidates.frame = CGRect(x: left + (column - width) / 2, y: y, width: width, height: height)
                y += height + 6
            }
            if !page.emptyHint.isHidden {
                page.emptyHint.frame = CGRect(x: left + (column - width) / 2, y: y, width: width, height: 66)
                y += 66
            }
            if !page.emptyButton.isHidden {
                y += 12
                let size = page.emptyButton.intrinsicContentSize
                page.emptyButton.frame = CGRect(x: left + (column - size.width) / 2, y: y, width: size.width, height: 28)
                y += 28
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

/// A link-coloured button of the page: Clear Filters (13 pt Semibold) and the sort's name with its chevron (12.5 pt).
package final class SearchPageLink: NSButton {
    /// The words.
    private var words = ""
    /// The size.
    private var size: CGFloat = 13
    /// Whether the chevron follows.
    private var chevron = false
    /// The link's own name for VoiceOver, which the words it shows never replace (the sort control is "Sorted by",
    /// its value the order shown); none names it by its words, as a plain link.
    package var spokenName: String? {
        didSet {
            setVoiceOverLabel(spokenName ?? (words.isEmpty ? nil : words))
        }
    }

    /// A link.
    package init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
    }

    /// Links are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `words` at `size`, with a chevron or not.
    package func show(_ words: String, size: CGFloat, chevron: Bool) {
        self.words = words
        self.size = size
        self.chevron = chevron
        if spokenName == nil, !chevron {
            setVoiceOverLabel(words)
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The words shown.
    package var shownWords: String {
        words
    }

    /// The words' attributes.
    private var attributes: [NSAttributedString.Key: Any] {
        [.font: FabricFont.font(size: size, weight: .semibold, design: .standard), .foregroundColor: FabricColor.color(.link)]
    }

    /// The words and the chevron.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: ceil((words as NSString).size(withAttributes: attributes).width + (chevron ? 5 + 9 : 0)), height: 17)
    }

    /// Draws the words and the chevron.
    override package func draw(_ dirtyRect: NSRect) {
        let size = (words as NSString).size(withAttributes: attributes)
        (words as NSString).draw(at: CGPoint(x: 0, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        if chevron, let image = FabricSymbol.image(SymbolUse(.chevronDown, 9, .semibold), hierarchicalColour: FabricColor.color(.link)) {
            image.draw(in: CGRect(x: size.width + 5, y: (bounds.height - image.size.height) / 2, width: image.size.width, height: image.size.height))
        }
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The click that only brings Fabric forward does nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// The pointing hand.
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// The 12 pt arc spinner before "Searching…" (`spinnerArc`), drawn still: the arc is the state, not a clock.
package final class SearchArcSpinner: NSView {
    /// Draws a three-quarter arc.
    override package func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        path.appendArc(withCenter: centre, radius: min(bounds.width, bounds.height) / 2 - 1, startAngle: 90, endAngle: 360)
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        FabricColor.color(.spinnerArc).setStroke()
        path.stroke()
    }

    /// Not read by VoiceOver: "Searching…" says it.
    override package func isAccessibilityElement() -> Bool {
        false
    }
}

/// A skeleton card while results load (C38): a 28 pt rounded block and 8 pt bars at 210 and 420 pt, no shimmer.
package final class SearchPageSkeletonCard: NSView {
    /// Its height.
    static let height: CGFloat = 72

    /// Draws the block and the bars.
    override package func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: SearchPageMetrics.cardRadius, yRadius: SearchPageMetrics.cardRadius)
        FabricColor.color(.resultCard).setFill()
        card.fill()
        FabricColor.color(.resultCardEdge).setStroke()
        card.stroke()
        FabricColor.color(.skeleton).setFill()
        NSBezierPath(roundedRect: CGRect(x: 16, y: 14, width: 28, height: 28), xRadius: 6, yRadius: 6).fill()
        NSBezierPath(roundedRect: CGRect(x: 54, y: 18, width: min(210, bounds.width - 70), height: 8), xRadius: 4, yRadius: 4).fill()
        NSBezierPath(roundedRect: CGRect(x: 54, y: 36, width: min(420, bounds.width - 70), height: 8), xRadius: 4, yRadius: 4).fill()
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }
}

/// The rows of the Files, Conversations and People kinds: the next piece of the page draws them as 3.6.3 says.
enum SearchPageRow {
    /// A row for `item`, when it is not a message.
    @MainActor
    static func make(_ item: SearchResultItem) -> NSView? {
        let label = searchLabel(FabricFont.font(size: 14, weight: .semibold, design: .standard))
        switch item {
        case .message: return nil
        case .file(let file): label.stringValue = file.file.name
        case .conversation(let conversation): label.stringValue = conversation.conversation.name
        case .person(let person): label.stringValue = person.name
        }
        label.textColor = FabricColor.color(.bodyText)
        return label
    }
}

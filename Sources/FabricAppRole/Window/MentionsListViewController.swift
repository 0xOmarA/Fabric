package import AppKit
package import FabricComponents
internal import FabricCore
package import FabricNotify
package import FabricPresentation
package import FabricRuntime
internal import FabricRichText
internal import FabricStrings
internal import FabricSync
package import FabricUI

/// The rail's Mentions view in the list pane (DESIGN.md 3.5.6, Slack's Activity slot): the account's mentions newest
/// first, applied once per frame from `MentionsListModel`. Each row shows the conversation and time, the sender and
/// the message; a click, or Return on the selected row, opens the conversation at the message, and Mentions stays the
/// view.
///
/// The list ends in a line that says what the server may still hold (`OlderMentions`): reaching it loads the next page,
/// the store's or the server's older mentions, so a short list on a new sign-in never looks final. "No Mentions" shows
/// only once the server has nothing older either.
///
/// ```swift
/// let mentions = MentionsListViewController(scheduler: scheduler, locale: locale) { destination in window.openMention(destination) }
/// mentions.show(MentionsListModel(own: device, rooms: .every, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter))
/// ```
package final class MentionsListViewController: NSViewController, FrameClient {
    /// A row's height.
    static let rowHeight = ActivityCardGeometry.mentionHeight

    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale texts are formatted in.
    private let locale: Locale
    /// Opens a row's message.
    private let open: (Destination) -> Void
    /// The photos wanted by this list, read through the window's account source.
    private let people: TimelinePeoplePhotos?
    /// Photos already shown elsewhere in this account's window.
    private let keptPictures: KeptPictures?
    /// The kit's heading, field and viewport.
    private var pane: MentionsListPane?
    /// The pane holds the keyboard while a replacement covers the table.
    package var keyboardTarget: NSView {
        if showsEmptyState || localFailure?.placement == .first, let pane {
            return pane
        }
        return table
    }
    /// Lets the window keep its list registration current as the empty state changes.
    package var keyboardTargetChanged: ((NSView) -> Void)?
    /// The rows.
    package let table = MentionsTable()
    /// The empty state and whether it currently replaces the table.
    private var emptyState: ContentStateView?
    /// The clock C38's 150 ms before "Loading mentions…" is read on; without one the first read shows no loading line.
    private let clock: (any InstantClock)?
    /// The wait before the loading line.
    private let loadingDelay = ModelTasks()
    /// "Loading mentions…" with the kit's arc, while the first local read has not answered after C38's delay.
    package private(set) var loadingState: TranscriptLoadStateView?
    /// Waits for the loading timer task to end after its clock advances or the timer is cancelled.
    package func loadingDelaySettled() async {
        await loadingDelay.settled()
    }

    /// Whether the wait before the loading line has started and not yet ended: the list starts it on the frame that
    /// first shows a pending read, so a test moves its clock only after this is true.
    package var loadingDelayStarted: Bool {
        loadingDelay.count > 0
    }

    /// Whether the first local read is pending.
    private var awaitsFirstRead = false
    /// Local failures replace a first read or sit just above retained rows.
    private enum LocalFailurePlacement: Equatable {
        /// No local rows have been read yet.
        case first
        /// The previous page stays visible and usable below the notice.
        case retained
    }
    /// The current local read failure, including its placement.
    private var localFailure: (placement: LocalFailurePlacement, notice: InlineNoticeView)?
    /// The local retry, distinct from the server history footer's retry.
    package var localReadRetry: NSButton? { initialFailure?.retry ?? localFailure?.notice.retry }
    /// The first read's failure with no row listed, in the rows' place: the end line's cell, so it reads as a failed page
    /// of older mentions does, the sentence centred with a compact Try Again action (one look for every retry of the
    /// list); nil otherwise.
    package var initialFailure: MentionsEndCell? { firstFailure?.cell }
    /// The view holding `initialFailure` at the top of the pane.
    private var firstFailure: MentionsFailureState?
    /// The server retry only runs when the local list is readable again.
    private var serverRetryAvailable: Bool { older.isFailed && localFailure == nil }
    /// The last viewport width used for the footer's measured row.
    private var footerWidth: CGFloat = 0
    /// The Mentions footer's status font.
    private var footerFont: NSFont { FabricFont.font(.mentionsRowContext) }
    /// The list shown.
    package private(set) var model: MentionsListModel?
    /// The rows the table shows.
    package private(set) var displayed: [MentionRow] = []
    /// What the end line says.
    package private(set) var older: OlderMentions = .notAsked
    /// Whether the conversations hold encrypted history this Mac cannot read yet, as the rows shown were read.
    package private(set) var history: EncryptedHistory = .readable
    /// What the account has that could bring an unreadable message's key: a mention this Mac cannot decrypt says what
    /// its row in the timeline says (`UndecryptableText`), remedy included; the window sets it as it sets the timeline's.
    package var undecryptableRemedies = UndecryptableRemedies.unknown {
        didSet {
            if undecryptableRemedies != oldValue, isViewLoaded {
                table.reloadData()
            }
        }
    }
    /// Whether the model's first read has been applied.
    private var loaded = false
    /// Whether the end line asked for the next page since the rows or the end line last changed.
    private var askedForMore = false
    /// Whether a frame is asked for.
    private var frameRequested = false

    /// A Mentions view applying at `scheduler`'s frames, opening messages through `open`.
    package init(
        scheduler: any FrameScheduling, locale: Locale, people: TimelinePeoplePhotos? = nil, keptPictures: KeptPictures? = nil,
        clock: (any InstantClock)? = nil, open: @escaping (Destination) -> Void
    ) {
        self.clock = clock
        self.scheduler = scheduler
        self.locale = locale
        self.people = people
        self.keptPictures = keptPictures
        self.open = open
        super.init(nibName: nil, bundle: nil)
        people?.onPhoto = { [weak self] photo in
            self?.updatePhoto(photo)
        }
    }

    /// Gives back this list's subscriptions when it closes.
    isolated deinit {
        people?.releaseAll()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the header, the table and the empty state.
    package override func loadView() {
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.onReturn = { [weak self] row in
            self?.open(row: row)
        }
        table.setAccessibilityLabel(L10n.mentionsListLabel())
        let pane = MentionsListPane(
            heading: L10n.mentionsHeader(), font: FabricFont.font(.headerTitle),
            ink: FabricColor.color(.nameText), fill: FabricColor.color(.tabField), table: table)
        pane.heading.setVoiceOverRole(.headingRole)
        self.pane = pane
        view = pane
    }

    /// Recalculates the native footer row when the viewport width changes.
    package override func viewDidLayout() {
        super.viewDidLayout()
        guard let width = pane?.scrollView.contentSize.width, width > 0, width != footerWidth else { return }
        footerWidth = width
        noteFooterHeight()
    }

    /// Shows `model`'s rows.
    package func show(_ model: MentionsListModel) {
        self.model = model
        people?.releaseAll()
        displayed = []
        older = .notAsked
        history = .readable
        loaded = false
        askedForMore = false
        showLocalFailure(nil)
        showEmptyState(false)
        table.reloadData()
        requestFrame()
    }

    /// Applies the model's rows.
    package func frame(_ tick: FrameTick) {
        frameRequested = false
        guard let model else {
            return
        }
        let (content, older) = withObservationTracking {
            (model.content, model.olderMentions)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let output: MentionRowsOutput? =
            switch content {
            case .loaded(let output), .failedKeeping(let output, _): output
            case .loading, .failed: nil
            }
        let failure: LocalFailurePlacement? = switch content {
        case .failed: .first
        case .failedKeeping: .retained
        case .loading, .loaded: nil
        }
        showLocalFailure(failure)
        let pending = if case .loading = content { true } else { false }
        showLoading(pending)
        apply(output?.items ?? [], older: older, history: output?.history ?? history, loaded: output != nil)
    }

    /// Applies a page from the list model and subscribes the senders it shows.
    func apply(_ items: [MentionRow], older: OlderMentions, history: EncryptedHistory, loaded: Bool) {
        showEmptyState(loaded && items.isEmpty && !older.mayHaveMore && history == .readable)
        guard items != displayed || older != self.older || history != self.history || loaded != self.loaded else {
            return
        }
        let nextEnd = loaded ? Self.endLine(of: older, history: history) : nil
        let endOnly = items == displayed && (nextEnd == nil) == (endLine == nil)
        let selectedMention = displayed.indices.contains(table.selectedRow) ? displayed[table.selectedRow].id : nil
        displayed = items
        people?.want(Set(items.compactMap { row in
            Self.senderHeader(of: row)?.senderAvatar.map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.rowPixels) }
        }))
        self.older = older
        self.history = history
        self.loaded = loaded
        askedForMore = false
        if endOnly {
            if nextEnd != nil {
                noteFooterHeight()
                table.reloadData(forRowIndexes: IndexSet(integer: displayed.count), columnIndexes: IndexSet(integer: 0))
            }
        } else {
            table.reloadData()
            keepSelection(on: selectedMention)
        }
    }

    /// Selects `mention` again at its row in the new page, so cards arriving above it keep its selection and the
    /// keyboard's Return target (B-86); nothing is selected once it leaves the list.
    private func keepSelection(on mention: EventId?) {
        guard let mention else {
            return
        }
        guard let index = displayed.firstIndex(where: { $0.id == mention }) else {
            table.deselectAll(nil)
            return
        }
        if table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
    }

    /// The author of a message the list can show.
    private static func senderHeader(of row: MentionRow) -> EventHeader? {
        guard case .shown(let content) = row.event else {
            return nil
        }
        return TimelineRowHeader.header(of: content)
    }

    /// Replaces just the pictures already on screen for this arrival. A cell created later reads the same photo.
    private func updatePhoto(_ photo: PersonPhoto) {
        guard let image = people?.images[photo] else {
            return
        }
        table.enumerateAvailableRowViews { view, index in
            guard displayed.indices.contains(index), let row = view as? RoomListRowView else {
                return
            }
            row.showMentionPhoto(image, for: displayed[index].id, address: photo.uri)
        }
    }

    /// What the end line says; nil while the list has none: the server keeps no list of older mentions and every
    /// encrypted conversation's history is readable here, so the list ends at its last row, or at "No Mentions", as it
    /// did before it could load older ones, and says nothing of it.
    package var endLine: String? {
        loaded ? Self.endLine(of: older, history: history) : nil
    }

    /// The end line's words for `older` and `history`: what the server may still hold while it may hold more; once it
    /// holds no more (or keeps no list), that older encrypted messages are still to be read here when some are, since
    /// the server never lists a mention inside one.
    private static func endLine(of older: OlderMentions, history: EncryptedHistory) -> String? {
        switch (older, history) {
        case (.notAsked, _), (.more, _): L10n.mentionsOlderNotLoaded()
        case (.loading, _): L10n.mentionsOlderLoading()
        case (.failed, _): L10n.mentionsOlderFailed()
        case (.none, .notReadableYet), (.unsupported, .notReadableYet): L10n.mentionsOlderEncryptedUnread()
        case (.none, .readable): L10n.mentionsOlderNone()
        case (.unsupported, .readable): nil
        }
    }

    /// Asks for the next page once, unless the last request failed (Try Again asks then).
    private func askForMore() {
        guard loaded, localFailure == nil, !askedForMore else {
            return
        }
        switch older {
        case .notAsked, .more: break
        case .loading, .none, .unsupported, .failed:
            guard case .loaded(let output)? = model?.content, case .available = output.more else {
                return
            }
        }
        askedForMore = true
        model?.loadMore()
    }

    /// Whether "No Mentions" shows in the rows' place.
    package var showsEmptyState: Bool {
        emptyState != nil
    }

    /// The end line's cell when the table includes its row.
    package var endCell: MentionsEndCell? {
        guard endLine != nil, table.numberOfRows > displayed.count else {
            return nil
        }
        return table.view(atColumn: 0, row: displayed.count, makeIfNecessary: true) as? MentionsEndCell
    }

    /// Try Again on the end line.
    @objc private func retryOlder(_ sender: Any?) {
        guard serverRetryAvailable else { return }
        askedForMore = true
        model?.loadMore()
    }

    /// The mention's identity, shown text and pictures already decoded by the account.
    package func words(of row: MentionRow) -> ActivityMentionCard.Content {
        let room = row.roomName.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? L10n.roomTitleUnnamed()
        let context = L10n.mentionsContext(room: room, time: row.time)
        let symbol: SymbolName? = switch row.roomMark {
        case .person: .personFill
        case .room(let access): access.sidebarSymbol
        case nil: nil
        }
        let glyph = symbol.flatMap { FabricSymbol.image(SymbolUse($0, 12, .regular)) }
        let parts = ActivityMentionCard.ContextParts(room: room, time: "· \(row.time)", glyph: glyph)
        guard case .shown(let content) = row.event, let header = Self.senderHeader(of: row) else {
            return ActivityMentionCard.Content(event: row.id, address: nil, context: context, sender: "", excerpt: "", picture: .unknown, contextParts: parts)
        }
        let excerpt: (text: String, mentions: [Range<Int>])
        if case .message(let message) = content, let target = TimelineText.ownMention(in: message) {
            excerpt = VisibleText.shown(of: message.document, marking: target)
        } else {
            let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale, remedies: undecryptableRemedies)
            excerpt = (TimelineText.summary(of: content, context: context), [])
        }
        let image = header.senderAvatar.flatMap { uri in
            people?.images[PersonPhoto(uri: uri, pixels: TimelinePeoplePhotos.rowPixels)] ?? keptPictures?.picture(of: uri)
        }
        return ActivityMentionCard.Content(
            event: row.id, address: header.senderAvatar, context: context, sender: TimelineText.senderName(header.senderLabel),
            excerpt: excerpt.text, picture: image.map { .photo(header.sender, $0) } ?? .generated(header.sender),
            contextParts: parts, ownMentions: excerpt.mentions)
    }

    /// Activates the row chosen by AppKit's click or Return handling.
    func open(row: Int) {
        guard displayed.indices.contains(row), let view = table.rowView(atRow: row, makeIfNecessary: true) as? RoomListRowView else {
            return
        }
        _ = view.onPress()
    }

    /// A click on a row opens its message.
    @objc private func rowClicked(_ sender: Any?) {
        open(row: table.clickedRow)
    }

    /// Says "Loading mentions…" in the rows' place once the first local read has been pending for C38's 150 ms; takes it
    /// away when the read answers, the empty state or the failure then taking its place as they apply.
    private func showLoading(_ pending: Bool) {
        guard pending != awaitsFirstRead else { return }
        awaitsFirstRead = pending
        loadingDelay.cancelAll()
        guard pending else {
            if loadingState != nil {
                loadingState = nil
                updateListReplacement(restoringKeyboardIn: nil)
            }
            return
        }
        guard let clock else { return }
        let deadline = clock.now().advanced(by: MotionToken.loadingDelay.duration)
        loadingDelay.spawn { [weak self] in
            guard (try? await clock.sleep(until: deadline)) != nil, let self, self.awaitsFirstRead else { return }
            let ink = FabricColor.color(.fixed(.metaText))
            let state = TranscriptLoadStateView(font: FabricFont.font(.prefsDescription), ink: ink, arcInk: { _ in ink })
            state.showWaiting(L10n.mentionsLoading())
            self.loadingState = state
            self.pane?.show(state)
        }
    }

    /// Shows or hides the empty state, the rows taking its place.
    private func showEmptyState(_ empty: Bool) {
        guard empty != showsEmptyState else { return }
        let state = empty ? SidebarActivityState.empty(
            title: L10n.mentionsEmptyTitle(), body: L10n.mentionsEmptyLine(), appearance: DesignAppearance(view.effectiveAppearance)) : nil
        let keyboardWindow = windowHoldingListKeyboard
        emptyState = state
        updateListReplacement(restoringKeyboardIn: keyboardWindow)
    }

    /// Reports the local read independently of the older-page footer.
    private func showLocalFailure(_ placement: LocalFailurePlacement?) {
        guard placement != localFailure?.placement else { return }
        let couldRetryServer = serverRetryAvailable
        let keyboardWindow = windowHoldingListKeyboard
        localFailure = placement.map { position in
            let notice = makeInlineRetryNotice(sentence: L10n.mentionsLocalReadFailed(), retry: .tryAgain { [weak self] in
                self?.model?.retryLocalRead()
            }, appearance: DesignAppearance(view.effectiveAppearance))
            return (position, notice)
        }
        firstFailure = placement == .first ? makeFirstFailure() : nil
        pane?.showNotice(placement == .retained ? localFailure?.notice : nil)
        updateListReplacement(restoringKeyboardIn: keyboardWindow)
        if couldRetryServer != serverRetryAvailable, endLine != nil, table.numberOfRows > displayed.count {
            noteFooterHeight()
            table.reloadData(forRowIndexes: IndexSet(integer: displayed.count), columnIndexes: IndexSet(integer: 0))
        }
    }

    /// The first read's failure as the end line draws a failed page, its Try Again reading the store again.
    private func makeFirstFailure() -> MentionsFailureState {
        let retry = recoveryButton(action: #selector(retryLocalRead(_:)))
        let cell = MentionsEndCell(line: L10n.mentionsLocalReadFailed(), font: footerFont, ink: FabricColor.color(.metaText), retryButton: retry)
        return MentionsFailureState(cell: cell, font: footerFont)
    }

    /// Uses the shared compact recovery face for the initial read and later pages.
    private func recoveryButton(action: Selector) -> ContentButton {
        let button = ContentButton(title: L10n.mentionsOlderRetry(), style: .smallOutlined)
        button.target = self
        button.action = action
        return button
    }

    /// The first read's Try Again: the store is read again.
    @objc private func retryLocalRead(_ sender: Any?) {
        model?.retryLocalRead()
    }

    /// Captures focus belonging to the current body before a replacement changes it.
    private var windowHoldingListKeyboard: NSWindow? {
        guard let window = pane.flatMap({ FormKit.window(of: $0) }), let responder = window.firstResponder,
              responder === keyboardTarget || responder === localReadRetry else { return nil }
        return window
    }

    /// Keeps the keyboard in Mentions when replacing its body, without taking it from another pane.
    private func updateListReplacement(restoringKeyboardIn window: NSWindow?) {
        if keyboardTarget !== table {
            window?.makeFirstResponder(keyboardTarget)
        }
        if let firstFailure {
            pane?.show(firstFailure)
        } else {
            pane?.show(emptyState)
        }
        keyboardTargetChanged?(keyboardTarget)
        if keyboardTarget === table {
            window?.makeFirstResponder(table)
        }
    }

    /// Changes the existing footer's native row height without resetting the table's selection or scroll position.
    private func noteFooterHeight() {
        if endLine != nil, table.numberOfRows > displayed.count {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: displayed.count))
        }
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard !frameRequested else {
            return
        }
        frameRequested = true
        scheduler.requestFrame(for: self)
    }
}

/// The rows.
extension MentionsListViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// The rows shown, then the end line.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        displayed.count + (endLine == nil ? 0 : 1)
    }

    /// The kit sets the pitch of an ordinary card and measures the footer at the list's width.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if displayed.indices.contains(row) { return Self.rowHeight }
        guard let endLine else { return MentionsEndCell.minimumHeight }
        let width = footerWidth > 0 ? footerWidth : (table.bounds.width > 0 ? table.bounds.width : ListContentHost.sidebarSize.width)
        return MentionsEndCell.height(forWidth: width, text: endLine, font: footerFont, showsRetry: serverRetryAvailable)
    }

    /// Only message rows are chosen.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        displayed.indices.contains(row)
    }

    /// Each mention uses the sidebar row component and captures the event destination at configuration time.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard displayed.indices.contains(row) else {
            return nil
        }
        let view = tableView.makeView(withIdentifier: RoomListRowView.mentionReuseIdentifier, owner: nil) as? RoomListRowView ?? RoomListRowView()
        view.identifier = RoomListRowView.mentionReuseIdentifier
        let mention = displayed[row]
        view.configure(words(of: mention), makePicture: Self.makePicture) { [weak self] in
            guard let self, displayed.contains(where: { $0.id == mention.id }) else {
                return false
            }
            open(mention.destination)
            return true
        }
        return view
    }

    /// Creates the picture at the shared row's requested size with the account's existing renderer.
    private static func makePicture(side: CGFloat) -> (view: AvatarView, display: (PersonPictureState) -> Void) {
        let portrait = AvatarView(side: side, surface: .card)
        return (portrait, { [weak portrait] state in
            if let image = state.pixels {
                portrait?.show(.photo(image))
            } else if let user = state.user {
                portrait?.show(.defaultAvatar(userID: user))
            } else {
                portrait?.show(.personNotKnown)
            }
        })
    }

    /// A mention has no cell view: its row view is its cell, as in the sidebar. The footer has its own controls and starts
    /// the next read.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayed.indices.contains(row) else {
            guard row == displayed.count, let line = endLine else {
                return nil
            }
            askForMore()
            let button = serverRetryAvailable ? recoveryButton(action: #selector(retryOlder(_:))) : nil
            return MentionsEndCell(
                line: line, font: footerFont, ink: FabricColor.color(.metaText),
                retryButton: button)
        }
        // No cell view in front of the mention's row: AppKit then serves the row view itself as the row's cell, which
        // reads its sender, conversation and words through its press target, as the sidebar's rows do. A blank cell
        // here was all VoiceOver read of every card (the owner's report of 2026-11-23).
        return nil
    }
}

/// The first read's failure at the top of the Mentions pane, in the rows' place: the end line's cell at the height it
/// takes in the list, so the sentence and its Try Again stand where a failed page's would.
final class MentionsFailureState: NSView {
    /// The cell.
    let cell: MentionsEndCell
    /// The cell's font, which its height is measured in.
    private let font: NSFont

    /// `cell`, measured in `font`.
    init(cell: MentionsEndCell, font: NSFont) {
        self.cell = cell
        self.font = font
        super.init(frame: .zero)
        addSubview(cell)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The cell stands at the top.
    override var isFlipped: Bool { true }

    /// The cell takes the width and the height the list would give its row.
    override func layout() {
        super.layout()
        let height = MentionsEndCell.height(forWidth: bounds.width, text: cell.line.stringValue, font: font, showsRetry: true)
        cell.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
    }
}

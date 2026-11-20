package import AppKit
package import FabricComponents
internal import FabricCore
package import FabricNotify
package import FabricPresentation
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
    /// The header's height.
    static let headerHeight: CGFloat = 46
    /// A row's height.
    static let rowHeight = ActivityCardGeometry.mentionHeight
    /// The end line's height.
    static let endHeight: CGFloat = 52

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
    /// The header, "Mentions".
    private let header = NSTextField(labelWithString: L10n.mentionsHeader())
    /// The scroll view.
    private let scrollView = NSScrollView()
    /// The rows.
    package let table = MentionsTable()
    /// The empty state's title.
    private let emptyTitle = NSTextField(labelWithString: L10n.mentionsEmptyTitle())
    /// The empty state's line.
    private let emptyLine = NSTextField(wrappingLabelWithString: L10n.mentionsEmptyLine())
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
        open: @escaping (Destination) -> Void
    ) {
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
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mention"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.onReturn = { [weak self] row in
            self?.open(row: row)
        }
        table.setAccessibilityLabel(L10n.mentionsListLabel())
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = table
        header.font = FabricFont.font(size: 18, weight: .black, design: .standard)
        header.setVoiceOverRole(.headingRole)
        emptyTitle.font = FabricFont.font(size: 15, weight: .bold, design: .standard)
        emptyTitle.alignment = .center
        emptyLine.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        emptyLine.alignment = .center
        let container = ActivityCardField(fill: FabricColor.color(.tabField))
        for part in [header, scrollView, emptyTitle, emptyLine] as [NSView] {
            container.addSubview(part)
        }
        view = container
        refreshColours()
        showEmptyState(false)
    }

    /// The header at the top, the rows under it, the empty state near the top of the pane.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        header.frame = NSRect(x: 16, y: bounds.height - Self.headerHeight + 10, width: max(bounds.width - 32, 0), height: 26)
        scrollView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - Self.headerHeight, 0))
        emptyTitle.frame = NSRect(x: 16, y: bounds.height - Self.headerHeight - 60, width: max(bounds.width - 32, 0), height: 22)
        emptyLine.frame = NSRect(x: 16, y: bounds.height - Self.headerHeight - 100, width: max(bounds.width - 32, 0), height: 36)
    }

    /// Colours follow the appearance.
    package override func viewDidAppear() {
        super.viewDidAppear()
        refreshColours()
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
        apply(output?.items ?? [], older: older, history: output?.history ?? history, loaded: output != nil)
    }

    /// Applies a page from the list model and subscribes the senders it shows.
    func apply(_ items: [MentionRow], older: OlderMentions, history: EncryptedHistory, loaded: Bool) {
        showEmptyState(loaded && items.isEmpty && !older.mayHaveMore && history == .readable)
        guard items != displayed || older != self.older || history != self.history || loaded != self.loaded else {
            return
        }
        let endOnly = items == displayed && (Self.endLine(of: older, history: history) == nil) == (endLine == nil)
        displayed = items
        people?.want(Set(items.compactMap { row in
            Self.senderHeader(of: row)?.senderAvatar.map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.rowPixels) }
        }))
        self.older = older
        self.history = history
        self.loaded = loaded
        askedForMore = false
        if endOnly {
            table.reloadData(forRowIndexes: IndexSet(integer: displayed.count), columnIndexes: IndexSet(integer: 0))
        } else {
            table.reloadData()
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
        table.enumerateAvailableRowViews { _, index in
            guard displayed.indices.contains(index), Self.senderHeader(of: displayed[index])?.senderAvatar == photo.uri,
                let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? MentionRowCell
            else {
                return
            }
            cell.card.showPhoto(image, for: displayed[index].id, address: photo.uri)
        }
    }

    /// What the end line says; nil while the list has none: the server keeps no list of older mentions and every
    /// encrypted conversation's history is readable here, so the list ends at its last row, or at "No Mentions", as it
    /// did before it could load older ones, and says nothing of it.
    package var endLine: String? {
        Self.endLine(of: older, history: history)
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
        guard loaded, !askedForMore else {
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
        !emptyTitle.isHidden
    }

    /// The end line's cell while the table shows it.
    package var endCell: MentionsEndCell? {
        guard endLine != nil, table.numberOfRows > displayed.count else {
            return nil
        }
        return table.view(atColumn: 0, row: displayed.count, makeIfNecessary: false) as? MentionsEndCell
    }

    /// Try Again on the end line.
    @objc private func retryOlder(_ sender: Any?) {
        askedForMore = true
        model?.loadMore()
    }

    /// Projects this account's message and prepared portrait into the kit.
    package func words(of row: MentionRow) -> ActivityMentionCard.Content {
        let room = row.roomName.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? row.room.rawValue
        let context = L10n.mentionsContext(room: room, time: row.time)
        guard case .shown(let content) = row.event, let header = Self.senderHeader(of: row) else {
            return ActivityMentionCard.Content(event: row.id, address: nil, context: context, sender: "", excerpt: "", picture: .unknown)
        }
        let body = TimelineText.summary(
            of: content, context: TimelineRowContext(
                backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale, remedies: undecryptableRemedies))
        let image = header.senderAvatar.flatMap { uri in
            people?.images[PersonPhoto(uri: uri, pixels: TimelinePeoplePhotos.rowPixels)] ?? keptPictures?.picture(of: uri)
        }
        return ActivityMentionCard.Content(
            event: row.id, address: header.senderAvatar, context: context, sender: TimelineText.senderName(header.senderLabel),
            excerpt: body, picture: image.map { .photo(header.sender, $0) } ?? .generated(header.sender))
    }

    /// Opens the message of the row at `row`.
    func open(row: Int) {
        guard displayed.indices.contains(row) else {
            return
        }
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? MentionRowCell
        _ = cell?.card.activate()
    }

    /// A click on a row opens its message.
    @objc private func rowClicked(_ sender: Any?) {
        open(row: table.clickedRow)
    }

    /// Shows or hides the empty state, the rows taking its place.
    private func showEmptyState(_ empty: Bool) {
        emptyTitle.isHidden = !empty
        emptyLine.isHidden = !empty
        scrollView.isHidden = empty
    }

    /// The header's and the empty state's colours in the current appearance.
    private func refreshColours() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            header.textColor = FabricColor.color(.nameText)
            emptyTitle.textColor = FabricColor.color(.nameText)
            emptyLine.textColor = FabricColor.color(.metaText)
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

    /// The kit measures the activity card. Pagination keeps its own footer height.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        displayed.indices.contains(row) ? Self.rowHeight : Self.endHeight
    }

    /// Only message rows are chosen.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        displayed.indices.contains(row)
    }

    /// AppKit supplies selection and keyboard emphasis. The kit owns the paint for each state.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        displayed.indices.contains(row) ? MentionCardTableRow() : nil
    }

    /// Synchronizes the hosted card when AppKit adds a row that was already chosen.
    package func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView as? MentionCardTableRow)?.updateCardSelection()
    }

    /// A row's cell: one element VoiceOver reads and presses; the end line, which asks for the next page.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayed.indices.contains(row) else {
            guard row == displayed.count, let line = endLine else {
                return nil
            }
            askForMore()
            let end = MentionsEndCell(line: line, retry: older.isFailed)
            end.retry.target = self
            end.retry.action = #selector(retryOlder(_:))
            return end
        }
        let event = displayed[row]
        return MentionRowCell(words: words(of: event)) { [weak self] in
            guard let self, displayed.contains(where: { $0.id == event.id }) else {
                return false
            }
            open(event.destination)
            return true
        }
    }
}

/// The Mentions table: Return on the selected row opens it.
package final class MentionsTable: NSTableView {
    /// Return on a row.
    var onReturn: (Int) -> Void = { _ in }

    /// Return or Enter opens the selected row; other keys move the selection as a table does.
    override package func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0 {
            onReturn(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}

/// The native table's row forwards selection and keyboard emphasis to its shared card.
final class MentionCardTableRow: NSTableRowView {
    /// The highlighted row changed.
    override var isSelected: Bool {
        didSet { updateCardSelection() }
    }

    /// The table gained or lost keyboard input.
    override var isEmphasized: Bool {
        didSet { updateCardSelection() }
    }

    /// Updates the one kit card when the cell is installed or AppKit's table state changes.
    func updateCardSelection() {
        guard numberOfColumns > 0, let cell = view(atColumn: 0) as? MentionRowCell else {
            return
        }
        cell.card.showSelection(isSelected, emphasized: isEmphasized)
    }

    /// Selection is drawn in the card's own rounded path.
    override func drawSelection(in dirtyRect: NSRect) {}
}

/// AppKit's cell supplies the native list target around the kit's Mentions content.
final class MentionRowCell: NSTableCellView {
    /// The complete activity card.
    let card: ActivityMentionCard
    /// The real row accessibility target used throughout the app.
    private let pressTarget = RowPressTarget()

    /// Creates a kit row, using the existing account picture adapter.
    init(words: ActivityMentionCard.Content, open: @escaping () -> Bool) {
        let portrait = AvatarView(side: ActivityCardGeometry.mentionPortraitSide, surface: .card)
        card = ActivityMentionCard(style: Self.cardStyle(), portrait: portrait) { [weak portrait] state in
            if let image = state.pixels {
                portrait?.show(.photo(image))
            } else if let user = state.user {
                portrait?.show(.defaultAvatar(userID: user))
            } else {
                portrait?.show(.personNotKnown)
            }
        }
        super.init(frame: .zero)
        card.show(words, open: open)
        addSubview(card)
        pressTarget.install(in: self)
        pressTarget.role = .button
        pressTarget.read = { [weak card] in card?.spokenLabel }
        pressTarget.press = { [weak card] in card?.activate() ?? false }
    }

    /// A table cell is built only with the row's content.
    required init?(coder: NSCoder) { nil }

    /// Gives the card the row's full pitch and current writing direction.
    override func layout() {
        super.layout()
        card.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        card.frame = bounds
        card.needsLayout = true
    }

    /// The card receives both updated text and background roles.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let contrast = ContrastSetting(DesignAppearance(effectiveAppearance))
        card.style = Self.cardStyle(contrast: contrast)
    }

    /// The same fonts with neutral inks that are shared with the grouped thread cards.
    private static func cardStyle(contrast: ContrastSetting = .standard) -> ActivityMentionCard.Style {
        ActivityMentionCard.Style(
            contextFont: FabricFont.font(.mentionsRowContext),
            senderFont: FabricFont.font(.mentionsRowName, list: .small),
            excerptFont: FabricFont.font(.mentionsRowMessage),
            contextInk: FabricColor.color(.fixed(.metaText), contrast: contrast),
            senderInk: FabricColor.color(.fixed(.nameText), contrast: contrast),
            excerptInk: FabricColor.color(.fixed(.bodyText), contrast: contrast),
            palette: .fabric(contrast: contrast))
    }
}

/// The Mentions list's end line (DESIGN.md 3.5.6): what the server may still hold, centred in 12 pt `metaText`, with Try
/// Again under it after a request failed.
package final class MentionsEndCell: NSTableCellView {
    /// The line.
    package let line = NSTextField(labelWithString: "")
    /// Try Again.
    package let retry = NSButton(title: L10n.mentionsOlderRetry(), target: nil, action: nil)

    /// The end line saying `line`, with Try Again when `retry`.
    init(line text: String, retry shown: Bool) {
        super.init(frame: .zero)
        line.stringValue = text
        line.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        line.alignment = .center
        line.lineBreakMode = .byTruncatingTail
        retry.bezelStyle = .inline
        retry.isHidden = !shown
        addSubview(line)
        addSubview(retry)
        refreshColours()
    }

    /// Cells are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The line centred, Try Again under it.
    override package func layout() {
        super.layout()
        let width = max(bounds.width - ActivityCardGeometry.mentionFooterInset * 2, 0)
        let lineTop = retry.isHidden ? bounds.midY + 8 : bounds.height - 6
        line.frame = CGRect(x: ActivityCardGeometry.mentionFooterInset, y: lineTop - 16, width: width, height: 16)
        let size = retry.fittingSize
        retry.frame = CGRect(x: (bounds.width - size.width) / 2, y: 4, width: size.width, height: size.height)
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The line's colour in the current appearance.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            line.textColor = FabricColor.color(.metaText)
        }
    }
}

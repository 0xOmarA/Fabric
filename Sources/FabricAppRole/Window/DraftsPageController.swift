package import AppKit
package import FabricComponents
package import FabricCore
package import FabricE2EE
package import FabricPresentation
internal import FabricRichText
internal import FabricProtocol
internal import FabricRuntime
package import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout
package import FabricUI
internal import Observation

/// The active tab, visible cards and selection to recover when history returns to Drafts & Sent.
nonisolated package struct DraftsPagePlace: Hashable, Sendable {
    /// Chooses which of the two lists owns this reading position.
    var showingSent = false
    /// The leading visible card and the portion hidden above the viewport.
    var anchor: PageAnchor<String>?
    /// The selected card’s stable identifier, which can differ from the first visible card.
    var selected: String?
    /// The extent to request again when returning to a paged Sent list.
    var sentRows: PageRows?
}

/// The Drafts & sent page (DESIGN.md 3.4.3), which the Home list's Drafts & sent link opens in the conversation card's
/// place, as Slack's Drafts & sent view: the page header over the Drafts and Sent tabs. Drafts lists every unsent draft of
/// the account, the most recently saved first, each its own card; a click opens its conversation or thread with the
/// draft in the message box, and the hovered card's Delete asks to delete it. Sent lists the messages the account sent, the
/// newest first, one card per day under the day's name; a click opens the message, in its thread for a reply. The
/// header's Edit, over drafts, chooses drafts as Slack's does: Select all in the tabs' place, a checkbox before each card,
/// a click choosing the card, Delete asking to delete the chosen and Done or Escape ending it.
///
/// ```swift
/// let page = DraftsPageController(sources: sources, actions: actions)
/// page.show(.drafts)
/// ```
package final class DraftsPageController: ProgrammaticViewController, TabContentWait {
    /// The page's tabs, in Slack's order.
    package enum Tab: String, CaseIterable {
        /// The unsent drafts.
        case drafts
        case sent
    }

    /// Where the page reads what it lists.
    package struct Sources {
        let own: OwnDevice
        let capabilities: LiveCapabilities
        let feed: ChangeFeed
        /// The window's drafts, held ones included.
        let drafts: DraftKeeper
        let sent: SentMessagesModel
        /// The account's store, which names each draft's conversation.
        let reader: any SnapshotReading
        /// The people's pictures.
        let people: any RoomAvatarImages
        let formatter: TimeFormatter
        /// The current local day, for the day names.
        let today: () -> TranscriptToday
        let tasks: ModelTasks
        /// The names the sent messages' pills read.
        let textLayout: TimelineTextLayout
        /// Distinctions the person already saw in the room list.
        let rooms: @MainActor () -> [RoomListItem]

        /// Sources from their parts.
        package init(
            own: OwnDevice, capabilities: LiveCapabilities, drafts: DraftKeeper, sent: SentMessagesModel, reader: any SnapshotReading, feed: ChangeFeed,
            people: any RoomAvatarImages, formatter: TimeFormatter, today: @escaping () -> TranscriptToday, tasks: ModelTasks,
            textLayout: TimelineTextLayout, rooms: @escaping @MainActor () -> [RoomListItem] = { [] }
        ) {
            self.textLayout = textLayout
            self.rooms = rooms
            self.feed = feed
            self.capabilities = capabilities
            self.own = own
            self.drafts = drafts
            self.sent = sent
            self.reader = reader
            self.people = people
            self.formatter = formatter
            self.today = today
            self.tasks = tasks
        }
    }

    /// What the page asks the window to do.
    package struct Actions {
        /// Opens a draft's conversation or thread with the draft in its message box.
        let openDraft: (DraftListing, Int) -> Void
        let reviewDraft: (DraftListing, String, RoomStanding) -> Void
        /// Opens a sent message, in its thread for a reply.
        let openSent: (SentMessage) -> Void
        /// Starts a new message.
        let newMessage: () -> Void
        /// Sends exactly the draft shown, including its selection of files.
        let sendDraft: (DraftListing) -> Void
        /// Informs the owner which unchanged draft was discarded so it can release matching contents.
        let discarded: (DraftListing, IndexSet) -> Void

        /// Asks the user before discarding unsent work.
        let confirmDelete: (Confirmation, @escaping @MainActor () -> Void) -> ShownPrompt?

        /// Actions from their parts.
        package init(
            openDraft: @escaping (DraftListing, Int) -> Void, reviewDraft: @escaping (DraftListing, String, RoomStanding) -> Void,
            openSent: @escaping (SentMessage) -> Void, newMessage: @escaping () -> Void,
            sendDraft: @escaping (DraftListing) -> Void = { _ in },
            discarded: @escaping (DraftListing, IndexSet) -> Void = { _, _ in },
            confirmDelete: @escaping (Confirmation, @escaping @MainActor () -> Void) -> ShownPrompt?
        ) {
            self.confirmDelete = confirmDelete
            self.sendDraft = sendDraft
            self.discarded = discarded
            self.openDraft = openDraft
            self.reviewDraft = reviewDraft
            self.openSent = openSent
            self.newMessage = newMessage
        }
    }

    package let header: PageHeaderView = {
        let header = PageHeaderView(title: L10n.draftsPageTitle())
        header.showsBottomLine = false
        return header
    }()
    /// The Drafts and Sent tabs.
    package let tabs = TabStripView(
        style: TabStripStyle(
            font: FabricFont.font(size: 13, weight: .bold, design: .standard), spacing: 28, underlineGap: 6.5, underlineHeight: 2, underlineRadius: 0,
            countFont: FabricFont.font(size: 13, weight: .regular, design: .standard))
    ) { appearance in
        let design = DesignAppearance(appearance)
        return TabStripColours(
            rest: FabricColor.resolved(.pageTabText, in: design).color, selected: FabricColor.resolved(.pageTabSelected, in: design).color,
            underline: FabricColor.resolved(.pageTabBar, in: design).color)
    }
    package let drafts = DraftsPageList(kind: .drafts)
    package let sent = DraftsPageList(kind: .sent)
    package var mayShowSomething: (() -> Void)?
    package var showsNothingYet: Bool { !(tab == .drafts ? drafts : sent).loaded }
    package private(set) var tab = Tab.drafts

    /// Captures the displayed list, including how far Sent has loaded.
    var pagePlace: DraftsPagePlace {
        let list = tab == .sent ? sent : drafts
        return DraftsPagePlace(
            showingSent: tab == .sent, anchor: list.readingPlace, selected: list.selectedID,
            sentRows: tab == .sent ? sources.sent.requestedRows : nil)
    }

    /// Stages the previous tab and card identities for the next list update.
    func restore(_ place: DraftsPagePlace) {
        tab = place.showingSent ? .sent : .drafts
        let list = place.showingSent ? sent : drafts
        list.returningTo = place.anchor
        list.returningSelection = place.selected
    }

    func leavePage() -> SentMessagesModel? {
        tab == .sent && sources.sent.holdForReopening() ? sources.sent : nil
    }

    /// The drafts listed, which the Drafts tab counts.
    private var draftCount = 0
    /// The exact drafts shown, used to check for intervening edits before acting on a card.
    private var entries: [TimelineKey: DraftListing] = [:]
    private var deleting: (card: DraftsPageCard, prompt: ShownPrompt)?
    /// The drafts Edit has chosen.
    package private(set) var selection = DraftsPageSelection<String>()
    /// Edit, over a Drafts tab that lists drafts.
    package private(set) lazy var editButton: SidebarOutlinedButton = {
        let button = SidebarOutlinedButton(title: L10n.draftsPageEdit())
        button.leadingGlyph = (IconOutline.edit.image(side: 13), 13, 4)
        button.target = self
        button.action = #selector(beginEditing(_:))
        return button
    }()
    /// Delete, while choosing: unavailable until a draft is chosen.
    package private(set) lazy var deleteChosenButton: SidebarOutlinedButton = {
        let button = SidebarOutlinedButton(title: L10n.draftsPageDeleteChosen(), look: .danger)
        button.target = self
        button.action = #selector(deleteChosen(_:))
        return button
    }()
    /// Done, while choosing.
    package private(set) lazy var doneButton: SidebarOutlinedButton = {
        let button = SidebarOutlinedButton(title: L10n.draftsPageDone())
        button.target = self
        button.action = #selector(endEditing(_:))
        return button
    }()
    /// Select all, in the tabs' place while choosing.
    private lazy var selectAll: DraftsSelectAllBar = {
        let bar = DraftsSelectAllBar()
        bar.onToggle = { [weak self] in self?.toggleAll() }
        return bar
    }()

    /// Where the page reads.
    private let sources: Sources
    /// What the page asks for.
    private let actions: Actions
    /// The number `DraftKeeper.observeChanges` gave.
    private var draftsObserver: Int?
    private let listeners: ModelTasks
    /// Whether a read of the drafts runs.
    private var readingDrafts = false
    /// Whether a draft changed while the drafts were read.
    private var draftsStale = false
    /// The empty Drafts tab.
    private lazy var draftsEmpty = Self.emptyState(.pencil, title: L10n.draftsPageEmptyTitle(), detail: L10n.draftsPageEmptyDetail(), button: newMessageButton)
    /// The empty Sent tab.
    private lazy var sentEmpty = Self.emptyState(.plane, title: L10n.draftsPageSentEmptyTitle(), detail: nil, button: nil)
    /// The empty Drafts tab's New Message.
    private lazy var newMessageButton: SidebarOutlinedButton = {
        let button = SidebarOutlinedButton(title: L10n.draftsPageNewMessage(), size: .medium)
        button.target = self
        button.action = #selector(startNewMessage(_:))
        return button
    }()

    /// A page reading `sources` and asking `actions`.
    package init(sources: Sources, actions: Actions) {
        self.sources = sources
        self.actions = actions
        listeners = ModelTasks(taskActivity: sources.feed.taskActivity)
        super.init()
    }

    /// Stops hearing of the drafts' changes.
    isolated deinit {
        deleting?.prompt.dismiss()
        if let draftsObserver {
            sources.drafts.stopObserving(draftsObserver)
        }
    }

    override package func viewDidLayout() {
        super.viewDidLayout()
        drafts.fitPreviews()
        sent.fitPreviews()
    }

    /// The header over the tabs over the lists.
    override package func loadView() {
        let root = DraftsPageView(
            header: header, tabs: tabs, lists: [drafts.scroll, sent.scroll], empties: [draftsEmpty, sentEmpty],
            buttons: [editButton, deleteChosenButton, doneButton], selectAll: selectAll)
        root.joinedWindow = { [weak self] in
            self?.drafts.installHover()
            self?.sent.installHover()
        }
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(L10n.draftsPageTitle())
        tabs.setAccessibilityLabel(L10n.draftsPageTabs())
        tabs.moveFocus = { button in FormKit.window(of: button)?.makeFirstResponder(button) }
        for list in [drafts, sent] {
            list.people = sources.people
            list.loadMore = { [weak self] in self?.sources.sent.loadMore() }
        }
        drafts.open = { [weak self] row in
            guard let self, case .draft(let key) = row.target else { return }
            if selection.editing {
                selection.toggle(row.id)
                updateShown()
            } else {
                open(row, for: key)
            }
        }
        drafts.delete = { [weak self] row in
            if case .draft = row.target { self?.confirmDeletion(of: [row.id]) }
        }
        drafts.edit = { [weak self] row in
            if case .draft(let key) = row.target { self?.open(row, for: key) }
        }
        drafts.send = { [weak self] row in
            if case .draft(let key) = row.target, row.draftOffset == 0 { self?.sendDraftNow(key) }
        }
        sent.open = { [weak self] row in
            if case .sent(let message) = row.target { self?.actions.openSent(message) }
        }
        view = root
        followParents()
        draftsObserver = sources.drafts.observeChanges { [weak self] in self?.refreshDrafts() }
        refreshDrafts()
        followSent()
        show(tab)
    }

    /// Shows `tab`'s list.
    package func show(_ tab: Tab) {
        self.tab = tab
        if tab != .drafts { selection.end() }
        _ = view
        showTabs()
        updateShown()
    }

    /// The tabs, Drafts with its count as Slack's reads.
    private func showTabs() {
        let drafts = StripItem(id: Tab.drafts.rawValue, title: L10n.draftsPageTabDrafts(), count: draftCount)
        tabs.show([drafts, StripItem(id: Tab.sent.rawValue, title: L10n.draftsPageTabSent())], selected: tab.rawValue) { [weak self] id in
            self?.show(Tab(rawValue: id) ?? .drafts)
        }
    }

    /// Even a loading list can take the first arrow keys. The page takes focus for an empty result.
    package var keyboardTarget: NSView {
        let list = tab == .drafts ? drafts : sent
        return list.loaded && list.isEmpty ? view : list.table
    }

    /// Puts the keyboard in the shown list.
    package func focus() {
        _ = view
        FormKit.window(of: view)?.makeFirstResponder(keyboardTarget)
        let list = tab == .drafts ? drafts : sent
        if list.loaded { list.table.openingSelection.finish(in: list.table) }
    }

    /// A parent can change or be redacted without any change to the draft.
    private func followParents() {
        let interest = RoomStandingDefinition().interest.union([.redactions, .decryption, .relations, .trust, .accountData])
        let subscription = sources.feed.subscribe(interest)
        listeners.spawn { [weak self] in
            for await _ in subscription.wakeups {
                guard let self else { break }
                let changes = subscription.drain()
                guard readingDrafts || entries.keys.contains(where: { key in
                    changes.contains { ChangeMatch.touches($0.changes, kinds: interest, room: key.room) }
                }) else { continue }
                // The local message changed. Keep the same draft values, files and order.
                let current = drafts.rows.compactMap { row -> DraftListing? in
                    guard case .card(let card) = row, card.draftOffset == 0, case .draft(let key) = card.target else { return nil }
                    return entries[key]
                }
                refreshDrafts(keeping: current)
            }
        }
    }

    private func refreshDrafts(keeping current: [DraftListing]? = nil) {
        guard !readingDrafts else {
            draftsStale = true
            return
        }
        readingDrafts = true
        let sources = self.sources
        sources.tasks.spawn { [weak self] in
            let read: [DraftListing]?
            if let current { read = current }
            else { read = try? await sources.drafts.drafts(of: sources.own.account) }
            let destinations = try? await DraftDestination.read(
                read?.map(\.key) ?? [], own: sources.own, capabilities: sources.capabilities.current, formatter: sources.formatter, reader: sources.reader)
            guard let self else { return }
            readingDrafts = false
            applyDrafts(destinations == nil ? nil : read, destinations: destinations ?? [:])
            if draftsStale {
                draftsStale = false
                refreshDrafts()
            }
        }
    }

    private func parentLine(_ context: DraftDestination) -> String {
        guard case .shown(let content) = context.parent,
            let preview = ComposerReplyPreview(content: content, names: sources.textLayout.names) else { return AppCopy.threadRootHidden }
        guard let name = preview.sender else { return preview.quote }
        let line = L10n.draftsPageThreadParent(sender: name, quote: UserText(preview.quote))
        switch context.repliesToDeletedParent {
        case .exact(let n): return line + "  ·  " + AppCopy.threadReplies(n)
        case .approximate(let n): return line + "  ·  " + AppCopy.threadRepliesAtLeast(n)
        case nil: return line
        }
    }

    /// Shows the drafts read, each its own card.
    private func applyDrafts(_ listed: [DraftListing]?, destinations: [TimelineKey: DraftDestination]) {
        let addresses = addresses(for: destinations.values.map(\.destination))
        var rows: [DraftsPageList.Row] = []
        for draft in listed ?? [] {
            guard let context = destinations[draft.key] else { continue }
            let destination = context.destination
            var thread = false
            if case .thread = draft.key.thread { thread = true }
            let detail = context.standing == .joined && thread ? parentLine(context) : nil
            let id = "\(draft.key.room.rawValue) \(draft.key.thread)"
            for offset in 0...draft.earlierCount {
                guard let message = sources.drafts.message(offset, in: draft) else { continue }
                let time = offset == 0 ? sources.formatter.time(of: ServerInstant(milliseconds: draft.savedAt)) : ""
                // Sending the active draft leaves the older slots alone. Its selection
                // should disappear instead of moving to the next oldest message.
                let ordinal = draft.earlierCount - offset
                rows.append(.card(DraftsPageCard(
                    id: ordinal == 0 ? id : "\(id) \(ordinal)", destination: destination, name: name(of: destination), inThread: thread,
                    text: Self.preview(of: message, editable: context.standing == .joined),
                    time: time, place: .alone, target: .draft(draft.key), draftOffset: offset,
                    address: addresses[destination.room], parent: detail, standing: context.standing,
                    fileNames: message.fileNames, needsComposer: draft.needsReview || draft.hasEarlierMessage || draft.poll != nil || draft.attachments.contains(where: \.needsFile))))
            }
        }
        let before = entries
        entries = Dictionary((listed ?? []).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        // A new message can occupy the same slot after editing or deleting a draft.
        // A checkmark must never transfer to the replacement.
        if !selection.chosen.isEmpty {
            for case .card(let card) in drafts.rows where selection.chosen.contains(card.id) {
                if case .draft(let key) = card.target, let current = entries[key], before[key]?.stillMatches(current) != true {
                    selection.toggle(card.id)
                }
            }
        }
        // A redacted or changed parent must also leave an open confirmation sheet.
        if let deleting, !rows.contains(.card(deleting.card)) { deleting.prompt.dismiss() }
        drafts.show(rows, failed: listed == nil)
        selection.list(rows.map(\.id))
        if rows.count != draftCount {
            draftCount = rows.count
            showTabs()
        }
        updateShown()
    }

    /// Shows the sent messages as they are read, and again each time they change.
    private func followSent() {
        let content = withObservationTracking {
            _ = sources.textLayout.style
            return sources.sent.content
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSent() }
        }
        switch content {
        case .loading: return
        case .failed: sent.show([], failed: true)
        case .loaded(let output), .failedKeeping(let output, _): sent.show(sentRows(output), failed: false, more: output.more == .available)
        }
        updateShown()
    }

    /// The sent messages under their days' names, each day one card.
    private func sentRows(_ output: SentMessagesOutput) -> [DraftsPageList.Row] {
        let today = sources.today()
        let addresses = addresses(for: output.items.map(\.destination))
        // An incoming message or a page extension need not typeset the previous pages again.
        var previous: [String: SentMessageBody] = [:]
        for case .card(let card) in sent.rows { previous[card.id] = card.body }
        var rows: [DraftsPageList.Row] = []
        for day in SentDay.group(output.items) {
            if let stamp = day.day {
                let separator = DaySeparatorItem(day: stamp, text: sources.formatter.day(of: day.messages[0].time))
                rows.append(.day(DayDividerLabel.text(of: separator, today: today, locale: sources.formatter.locale)))
            }
            for (index, message) in day.messages.enumerated() {
                let body = sentBody(of: message)
                var card = DraftsPageCard(
                    id: message.id.rawValue, destination: message.destination, name: name(of: message.destination), inThread: message.root != nil,
                    text: body.spoken,
                    time: message.timeText, place: .of(index, in: day.messages.count), target: .sent(message), address: addresses[message.room])
                card.body = previous[card.id].flatMap { $0 == body ? $0 : nil } ?? body
                rows.append(.card(card))
            }
        }
        return rows
    }

    private func sentBody(of message: SentMessage) -> SentMessageBody {
        let layout = sources.textLayout
        guard case .shown(let content) = message.event else { return SentMessageBody(document: .empty, layout: layout) }
        let item = TimelineItem(id: .item(.event(message.id)), content: content)
        if let row = layout.textRow(for: item, width: .narrowest) {
            return SentMessageBody(document: row.document, layout: layout, row: row)
        }
        let context = TimelineRowContext(
            backward: .idle, freshness: .neverLoaded, names: layout.names, locale: sources.formatter.locale, remedies: .unknown)
        var summary = TimelineText.summary(of: content, context: context)
        var blocks: [RichBlock] = []
        if case .media(let media) = content {
            if media.kind == .file { summary = media.media.fileName(body: media.body.revealForDisplay()).value }
            if let caption = media.caption { blocks = caption.document.blocks }
        }
        blocks.append(.paragraph([.text(UserText(summary))]))
        return SentMessageBody(document: RichDocument(blocks: blocks), layout: layout)
    }

    private func addresses(for destinations: [ConversationDestination]) -> [RoomId: RoomListItem.AddressLabel] {
        var rooms: [RoomId: (name: String, address: String?)] = [:]
        for destination in destinations where rooms[destination.room] == nil {
            rooms[destination.room] = (name(of: destination), destination.person?.rawValue)
        }
        return RoomListItem.addressLabels(for: rooms, in: sources.rooms(), own: sources.own.user)
    }

    /// The conversation's name as its row says it.
    private func name(of destination: ConversationDestination) -> String {
        RoomListText.title(destination.title, locale: sources.formatter.locale)
    }

    /// `text` with its line breaks as spaces.
    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func copyText(of draft: DraftListing) -> String {
        let text = PlainProjection.text(of: draft.document, for: .export, names: NoMentionNames()).revealForDisplay()
        guard let poll = draft.poll else { return text }
        return ([text] + poll.answers.map { "• " + $0 }).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Include file names in the preview, including when there is no caption.
    private static func preview(of draft: DraftListing, editable: Bool) -> String {
        let question = VisibleText.shown(of: draft.document).split(whereSeparator: \.isNewline).joined(separator: "\n")
        let caption: String
        if let poll = draft.poll {
            let count = L10n.pollEditorChoiceCount(count: poll.answers.count)
            caption = question.isEmpty ? count : count + "  ·  " + question
        } else {
            caption = question
        }
        guard !draft.fileNames.isEmpty else { return caption }
        let recovery = editable && draft.attachments.contains(where: \.needsFile) ? L10n.composerFileReattach() : ""
        return [recovery, caption, oneLine(draft.fileNames.joined(separator: ", "))].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    private func open(_ card: DraftsPageCard, for key: TimelineKey) {
        guard let draft = entries[key], drafts.rows.contains(.card(card)) else { return }
        if card.reviewOnly {
            guard let message = sources.drafts.message(card.draftOffset, in: draft) else { return }
            actions.reviewDraft(message, card.recipient, card.standing)
        } else {
            actions.openDraft(draft, card.draftOffset)
        }
    }

    /// Resuming a draft promotes it to the editor. Back should find that message
    /// in the first slot for its conversation, even if the other notes moved.
    func rememberEditor(for key: TimelineKey) {
        guard let index = drafts.rows.firstIndex(where: { row in
            guard case .card(let card) = row else { return false }
            return card.target == .draft(key) && card.draftOffset == 0
        }) else { return }
        drafts.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    /// Even a stale Send click cannot submit files or mark text as sent after leaving.
    private var checkingSend: Set<TimelineKey> = []

    @discardableResult
    package func sendDraftNow(_ key: TimelineKey) -> Bool {
        guard let draft = entries[key], draft.files === sources.drafts.files(for: key),
            let row = drafts.rows.first(where: { row in
                if case .card(let card) = row { return card.target == .draft(key) }
                return false
            }), case .card(let card) = row, !card.reviewOnly, !card.needsComposer, checkingSend.insert(key).inserted else { return false }
        let sources = self.sources
        sources.tasks.spawn { [weak self] in
            let standing = await DraftDestination.standing(key, own: sources.own, capabilities: sources.capabilities.current, reader: sources.reader)
            guard let self else { return }
            checkingSend.remove(key)
            guard entries[key]?.stillMatches(draft) == true, draft.files === sources.drafts.files(for: key) else { return }
            if standing == .joined {
                actions.sendDraft(draft)
            } else {
                refreshDrafts()
                actions.reviewDraft(draft, card.recipient, standing)
            }
        }
        return true
    }

    /// Keep the selection intact until confirmation. A draft edited while the question is up must survive.
    private func confirmDeletion(of ids: [String]) {
        let requested = Set(ids)
        guard !requested.isEmpty else { return }
        var groups: [TimelineKey: IndexSet] = [:]
        var single: DraftsPageCard?
        for case .card(let card) in drafts.rows where requested.contains(card.id) {
            guard case .draft(let key) = card.target else { return }
            groups[key, default: []].insert(card.draftOffset)
            if ids.count == 1 { single = card }
        }
        let originals = groups.keys.compactMap { entries[$0] }
        guard originals.count == groups.count, groups.values.reduce(0, { $0 + $1.count }) == ids.count else { return }
        var detail = L10n.draftsPageDeleteWarning()
        if let card = single {
            let title = (card.inThread ? L10n.draftsPageThreadIn() + " " : "") + card.recipient
            let quote = originals.first?.hasEarlierMessage == true ? PlainProjection.line(of: card.text, limit: 160).revealForDisplay() : nil
            detail = [title, card.parent, quote, detail].compactMap { $0 }.joined(separator: "\n")
        }
        let question = Confirmation(
            message: L10n.draftsPageDeleteQuestion(count: ids.count), detail: detail,
            confirmTitle: L10n.draftsPageDeleteChosen(), destructive: true, defaultButton: .cancel, reach: .onlyHere)
        let prompt = actions.confirmDelete(question) { [weak self, single, groups] in
            guard let self else { return }
            if let single, !self.drafts.rows.contains(.card(single)) { return }
            let drafts = sources.drafts
            for draft in originals {
                let key = draft.key
                guard let offsets = groups[key], entries[key]?.stillMatches(draft) == true,
                    drafts.files(for: key) === draft.files else { continue }
                actions.discarded(draft, offsets)
                sources.tasks.spawn {
                    try? await drafts.discard(draft, offsets: offsets)
                }
            }
        }
        if let single, let prompt, prompt.isShown {
            deleting = (single, prompt)
            prompt.whenGone { [weak self] in self?.deleting = nil }
        }
    }

    /// Shows the selected tab's list, or its empty state when it lists nothing, and Edit's buttons, bar and checkboxes.
    private func updateShown() {
        defer { mayShowSomething?() }
        guard isViewLoaded else { return }
        let showsDrafts = tab == .drafts
        // Move the keyboard before hiding its table. AppKit otherwise puts it in global search.
        if let window = FormKit.window(of: view), let focused = window.firstResponder,
            focused === drafts.table || focused === sent.table || focused === view,
            focused !== keyboardTarget
        {
            let next = showsDrafts ? drafts : sent
            if !next.isEmpty { next.scroll.isHidden = false }
            window.makeFirstResponder(keyboardTarget)
        }
        drafts.scroll.isHidden = !showsDrafts || drafts.loaded && drafts.isEmpty
        sent.scroll.isHidden = showsDrafts || sent.loaded && sent.isEmpty
        draftsEmpty.isHidden = !showsDrafts || !drafts.isEmpty || !drafts.loaded
        sentEmpty.isHidden = showsDrafts || !sent.isEmpty || !sent.loaded
        let editing = selection.editing
        editButton.isHidden = editing || !showsDrafts || drafts.isEmpty
        deleteChosenButton.isHidden = !editing
        deleteChosenButton.isEnabled = !selection.chosen.isEmpty
        doneButton.isHidden = !editing
        tabs.isHidden = editing
        selectAll.isHidden = !editing
        selectAll.show(chosen: selection.chosen.count)
        (view as? DraftsPageView)?.editing = editing
        view.needsLayout = true
        let chosen = selection.chosen
        drafts.showChoosing(editing) { chosen.contains($0.id) }
    }

    /// Edit: starts choosing drafts.
    @objc private func beginEditing(_ sender: Any?) {
        selection.begin()
        updateShown()
    }

    /// Done: stops choosing.
    @objc private func endEditing(_ sender: Any?) {
        selection.end()
        updateShown()
        focus()
    }

    /// Delete: deletes the chosen drafts as a card's Delete does; choosing ends once none is left.
    @objc private func deleteChosen(_ sender: Any?) {
        confirmDeletion(of: selection.chosenInOrder)
    }

    /// The bar's box: chooses every draft while none is chosen, else lets them go.
    private func toggleAll() {
        selection.toggleAll()
        updateShown()
    }

    /// Escape leaves edit mode or clears the keyboard selection. The page
    /// remains open, and a second Escape cannot act on the covered room.
    override package func cancelOperation(_ sender: Any?) {
        if selection.editing {
            endEditing(sender)
        } else {
            let list = tab == .drafts ? drafts : sent
            list.table.deselectAll(nil)
        }
    }

    @objc private func startNewMessage(_ sender: Any?) {
        actions.newMessage()
    }

    /// An empty tab's state: Slack's title, its words and its button.
    private static func emptyState(_ artwork: OutgoingIllustration, title: String, detail: String?, button: NSButton?) -> ContentStateView {
        let heading = ContentStateView.makeLabel(styled(title, font: FabricFont.font(size: 18, weight: .black, design: .standard)))
        let details = detail.map { [ContentStateView.makeLabel(styled(ContentStateView.keepingLastWordsTogether($0), font: FabricFont.font(size: 15, weight: .regular, design: .standard)))] } ?? []
        let state = ContentStateView(
            placement: .emptyPage, spokenText: ([title] + (detail.map { [$0] } ?? [])).joined(separator: " "),
            illustration: artwork.view(), heading: heading, details: details, actions: button.map { [$0] } ?? [])
        state.isHidden = true
        return state
    }

    /// `text` centred on Slack's 22.5 pt lines in `font` and the body ink.
    private static func styled(_ text: String, font: NSFont) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22.5
        paragraph.maximumLineHeight = 22.5
        paragraph.alignment = .center
        return NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: FabricColor.color(.bodyText), .paragraphStyle: paragraph,
            .baselineOffset: max((22.5 - (font.ascender - font.descender)) / 2, 0),
        ])
    }
}

/// One card of the page: a draft or a sent message, as its row draws it.
package struct DraftsPageCard: Equatable {
    /// Where the row stands in its day's card.
    package enum Place: Equatable {
        /// A card of its own.
        case alone
        /// The day's first.
        case first
        /// Between the day's first and last.
        case middle
        /// The day's last.
        case last

        /// The place of the row at `index` of a card's `count`.
        static func of(_ index: Int, in count: Int) -> Place {
            switch (index == 0, index == count - 1) {
            case (true, true): .alone
            case (true, false): .first
            case (false, true): .last
            case (false, false): .middle
            }
        }
    }

    /// What a click opens.
    package enum Target: Equatable {
        /// A draft's conversation or thread.
        case draft(TimelineKey)
        case sent(SentMessage)
    }

    /// The row's identity, stable across reads.
    package let id: String
    package let destination: ConversationDestination
    /// Its name.
    package let name: String
    /// Whether the draft or message is in a thread of it.
    package let inThread: Bool
    /// The draft preview or the spoken text of the complete sent message.
    package let text: String
    package let time: String
    /// Where the row stands in its card.
    package let place: Place
    /// What a click opens.
    package let target: Target
    /// Position in the conversation's saved messages, newest first.
    package var draftOffset = 0
    var body: SentMessageBody?
    package var address: RoomListItem.AddressLabel?
    var recipient: String { address.map { name + " · " + $0.full } ?? name }
    /// The parent that distinguishes replies in the same conversation.
    package var parent: String?
    package var standing: RoomStanding = .joined
    var reviewOnly: Bool { standing != .joined }
    var contextLine: String? {
        switch standing {
        case .joined: parent
        case .left, .banned, .bannedWithoutHistory, .invited, .notJoined: L10n.draftsPageNotInRoom()
        default: L10n.draftsPageReviewOnly()
        }
    }
    /// Attachment names in sending order for the count and its hover text.
    package var fileNames: [String] = []
    /// Polls need their answer editor. Missing or changed files need the attachment controls.
    var needsComposer = false
}

/// Which drafts the Drafts tab's Edit has chosen, as Slack's Edit: Edit starts choosing, a card or its checkbox chooses
/// one or lets it go, the bar's box chooses every one while none is chosen and lets every chosen one go otherwise,
/// Delete takes the chosen and choosing ends once no draft is left, and Done ends it.
nonisolated package struct DraftsPageSelection<Key: Hashable>: Equatable {
    /// Whether drafts are being chosen.
    package private(set) var editing = false
    package private(set) var chosen: Set<Key> = []
    /// The drafts listed, in their order.
    package private(set) var listed: [Key] = []

    /// Nothing listed or chosen.
    package init() {}

    /// Lists `keys`: a chosen draft no longer listed drops out, and choosing ends once none is listed.
    package mutating func list(_ keys: [Key]) {
        listed = keys
        chosen.formIntersection(keys)
        if keys.isEmpty { end() }
    }

    /// Starts choosing with none chosen; not while nothing is listed.
    package mutating func begin() {
        guard !listed.isEmpty else { return }
        editing = true
        chosen = []
    }

    /// Ends choosing.
    package mutating func end() {
        editing = false
        chosen = []
    }

    /// Chooses the listed draft `key`, or lets it go.
    package mutating func toggle(_ key: Key) {
        guard editing, listed.contains(key) else { return }
        if chosen.remove(key) == nil { chosen.insert(key) }
    }

    /// Whether every listed draft is chosen.
    package var allChosen: Bool {
        !listed.isEmpty && chosen.count == listed.count
    }

    /// Chooses every listed draft while none is chosen, else lets every chosen one go, as the bar's ticked box does.
    package mutating func toggleAll() {
        guard editing else { return }
        chosen = chosen.isEmpty ? Set(listed) : []
    }

    /// Asking for confirmation leaves the drafts selected until the refreshed list says they are gone.
    package var chosenInOrder: [Key] {
        listed.filter(chosen.contains)
    }
}

/// One tab's list: its table, rows and hover.
@MainActor
package final class DraftsPageList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// Which tab.
    package enum Kind {
        /// Drafts share one list, with actions under the pointer.
        case drafts
        /// Sent: days' names over a card per day.
        case sent
    }

    /// One row.
    package enum Row: Equatable {
        case day(String)
        /// A card or a part of one.
        case card(DraftsPageCard)

        /// The row's identity.
        var id: String {
            switch self {
            case .day(let words): "day " + words
            case .card(let card): card.id
            }
        }
    }

    package let table = MentionsTable()
    package let scroll = ListScrollView()
    package private(set) var rows: [Row] = []
    /// Where to resume once the requested cards are available.
    var returningTo: PageAnchor<String>?
    /// Card to select after resolving the saved position against the new rows.
    var returningSelection: String?
    /// The selected card by identity so insertions do not move the selection to another message.
    var selectedID: String? {
        rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : returningSelection
    }

    /// Captures the visible offset separately from the selected card.
    var readingPlace: PageAnchor<String>? {
        returningTo ?? PageAnchor(table: table, scroll: scroll) { rows.indices.contains($0) ? rows[$0].id : nil }
    }
    /// Whether a read answered.
    package private(set) var loaded = false
    /// Opens a card's draft or message.
    var open: (DraftsPageCard) -> Void = { _ in }
    var delete: (DraftsPageCard) -> Void = { _ in }
    /// Opens a card's draft in its conversation's message box.
    var edit: (DraftsPageCard) -> Void = { _ in }
    /// Sends a card's draft as it stands.
    var send: (DraftsPageCard) -> Void = { _ in }
    /// Asks for more rows.
    var loadMore: () -> Void = {}
    /// The people's pictures.
    var people: (any RoomAvatarImages)?
    /// Which tab.
    private let kind: Kind
    /// Whether the store holds more rows.
    private var more = false
    /// Whether drafts are being chosen.
    private var choosing = false
    private var chosen: (DraftsPageCard) -> Bool = { _ in false }
    /// The rows' one hover.
    private let hover = HoverTracker<String>()
    /// The scrolls the hover follows.
    private var scrolled: NotificationObservation?

    /// An empty list of `kind`.
    package init(kind: Kind) {
        self.kind = kind
        super.init()
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.onReturn = { [weak self] row in self?.press(row) }
        table.openingSelection.begin()
        table.setAccessibilityLabel(kind == .drafts ? L10n.draftsPageTabDrafts() : L10n.draftsPageTabSent())
        scroll.show(table)
        scroll.isHidden = true
        hover.element = { [weak self] point in self?.card(at: point) }
        hover.changed = { [weak self] old, new in
            if let old { self?.row(old)?.showHover(false) }
            if let new { self?.row(new)?.showHover(true) }
        }
        if kind == .drafts {
            hover.nearActions = { [weak self] id, point in self?.row(id)?.nearActions(at: point) == true }
            hover.offerActions = { [weak self] id in self?.row(id)?.offerActions() }
        }
        scroll.onWheel = { [weak hover] in hover?.pauseUntilPointerMoves() }
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolled = NotificationObservation(center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost) {
            [weak self] in self?.hover.recompute()
        }
    }

    /// Whether the list shows no row.
    package var isEmpty: Bool {
        rows.isEmpty
    }

    /// Puts the hover on the list's scroll view, in its window.
    func installHover() {
        hover.install(on: scroll)
        hover.recompute()
    }

    /// Shows `rows`; `more` says the store holds more.
    func show(_ rows: [Row], failed: Bool, more: Bool = false) {
        loaded = true
        defer {
            // A direct jump can prepare Sent offscreen. Its arrows belong to
            // the list once it is mounted, never to the outgoing conversation.
            if FormKit.window(of: table) != nil { table.openingSelection.finish(in: table) }
        }
        self.more = more
        guard rows != self.rows else { return }
        let anchor = scroll.contentView.bounds.minY > 0 ? readingPlace : returningTo
        let selected = selectedID
        self.rows = rows
        hover.forget()
        table.reloadData()
        if let selected, let index = rows.firstIndex(where: { $0.id == selected }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        if !rows.isEmpty {
            returningSelection = nil
            returningTo = anchor
            restorePosition()
        }
        hover.install(on: scroll)
        hover.recompute()
    }

    /// Shows the checkboxes while `choosing`, ticked where `chosen` says, or drops them.
    func showChoosing(_ choosing: Bool, chosen: @escaping (DraftsPageCard) -> Bool) {
        self.choosing = choosing
        fitPreviews()
        self.chosen = chosen
        table.enumerateAvailableRowViews { view, index in
            guard let view = view as? DraftsPageRowView, rows.indices.contains(index), case .card(let card) = rows[index] else { return }
            view.showChoosing(choosing, chosen: choosing && chosen(card))
        }
    }

    /// The card under `point` (window coordinates), by its identity.
    private func card(at point: CGPoint) -> String? {
        let local = table.convert(point, from: nil)
        let index = table.row(at: local)
        guard rows.indices.contains(index), case .card(let card) = rows[index],
            let view = table.rowView(atRow: index, makeIfNecessary: false) as? DraftsPageRowView,
            view.cardFrame.contains(view.convert(point, from: nil))
        else {
            return nil
        }
        return card.id
    }

    private func row(_ id: String) -> DraftsPageRowView? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return table.rowView(atRow: index, makeIfNecessary: false) as? DraftsPageRowView
    }

    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    private var previewWidth: CGFloat = 0

    /// A cached list can arrive before its first layout. Restoring against placeholder
    /// heights would clamp an offset deep inside a long message to the top of the page.
    private func restorePosition() {
        guard let anchor = returningTo, !rows.isEmpty, previewWidth > 0, scroll.contentSize.height > 0,
              FormKit.window(of: table) != nil else { return }
        returningTo = nil
        anchor.restore(table: table, scroll: scroll) { key in rows.firstIndex { $0.id == key } }
    }

    func fitPreviews() {
        defer { restorePosition() }
        let content = NSScrollView.contentSize(
            forFrameSize: scroll.bounds.size, horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
            borderType: scroll.borderType, controlSize: scroll.verticalScroller?.controlSize ?? .regular, scrollerStyle: scroll.scrollerStyle)
        let width = DraftsPageRowView.textWidth(in: content.width, choosing: choosing)
        guard width > 0, width != previewWidth else { return }
        previewWidth = width
        if returningTo == nil { returningTo = readingPlace }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: rows.indices))
        }
    }

    /// A day's name over its card, or a card's row: a draft's with room above it.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .day: DraftsPageDayRowView.height
        case .card(let card): DraftsPageRowView.height(for: card, width: previewWidth) + topGap(at: row)
        }
    }

    /// Sent already has a day heading above the first row.
    private func topGap(at row: Int) -> CGFloat {
        kind == .drafts && row == 0 ? 12 : 0
    }

    /// The row's view, asking for more rows near the end.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if more, row >= rows.count - 10 {
            more = false
            loadMore()
        }
        switch rows[row] {
        case .day(let words):
            let view = tableView.makeView(withIdentifier: DraftsPageDayRowView.reuse, owner: nil) as? DraftsPageDayRowView ?? DraftsPageDayRowView()
            view.show(words)
            return view
        case .card(let card):
            let view = tableView.makeView(withIdentifier: DraftsPageRowView.reuse, owner: nil) as? DraftsPageRowView ?? DraftsPageRowView()
            let place = kind == .drafts ? DraftsPageCard.Place.of(row, in: rows.count) : card.place
            view.show(card, gap: topGap(at: row), place: place, people: people)
            view.showChoosing(choosing, chosen: choosing && chosen(card))
            view.showHover(hover.current == card.id)
            if hover.offered == card.id { view.offerActions() }
            view.onPress = { [weak self] in
                guard let self, let index = rows.firstIndex(where: { $0.id == card.id }) else { return }
                if kind == .sent { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
                press(index)
            }
            view.onDelete = { [weak self] in self?.delete(card) }
            view.onEdit = { [weak self] in self?.edit(card) }
            view.onSend = { [weak self] in self?.send(card) }
            return view
        }
    }

    /// The rows draw everything; no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }

    /// A card's row can be chosen with the keyboard, a day's name not.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .card = rows[row] { return true }
        return false
    }

    /// A click on a card opens it.
    @objc private func clicked(_ sender: Any?) {
        press(table.clickedRow)
    }

    /// Opens the card of `row`.
    private func press(_ row: Int) {
        guard rows.indices.contains(row), case .card(let card) = rows[row] else { return }
        open(card)
    }
}

/// The page's view: the header along the top with its buttons at the trailing end, the tabs under it, or Select all
/// while choosing, and the shown list or empty state in the field below.
private final class DraftsPageView: FlippedProgrammaticView {
    /// Keep focus on this page even when neither table is visible.
    override var acceptsFirstResponder: Bool { true }

    /// The tab strip's band.
    static let stripHeight: CGFloat = 32.5
    /// Select all's band.
    static let selectBarHeight: CGFloat = 36
    /// The last button's end from the trailing edge.
    static let buttonsInset: CGFloat = 28
    /// The room between two buttons.
    static let buttonsGap: CGFloat = 4
    /// The first tab's words from the leading edge.
    static let stripInset: CGFloat = 24

    private let header: PageHeaderView
    private let tabs: TabStripView
    /// The lists' scroll views.
    private let lists: [NSView]
    /// The empty states.
    private let empties: [NSView]
    /// The header's buttons, in reading order.
    private let buttons: [NSView]
    private let selectAll: NSView
    /// Hears the page join a window.
    var joinedWindow: () -> Void = {}
    /// Whether drafts are being chosen: Select all's band in the strip's place.
    var editing = false {
        didSet {
            guard editing != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }

    init(header: PageHeaderView, tabs: TabStripView, lists: [NSView], empties: [NSView], buttons: [NSView], selectAll: NSView) {
        self.header = header
        self.tabs = tabs
        self.lists = lists
        self.empties = empties
        self.buttons = buttons
        self.selectAll = selectAll
        super.init(frame: .zero)
        for view in lists + empties + [header, tabs, selectAll] + buttons {
            addSubview(view)
        }
    }

    /// The band under the header.
    private var bandHeight: CGFloat {
        editing ? Self.selectBarHeight : Self.stripHeight
    }

    /// The lists' hover follows the new window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if FormKit.window(of: self) != nil { joinedWindow() }
    }

    /// The header with its shown buttons and the strip or Select all along the top; the lists and empty states fill the rest.
    override func layout() {
        super.layout()
        let top = min(PageHeaderView.height, bounds.height)
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        var x = bounds.width - Self.buttonsInset
        for button in buttons.reversed() where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: x - size.width, y: (top - size.height) / 2, width: size.width, height: size.height)
            x = button.frame.minX - Self.buttonsGap
        }
        let tabsSize = tabs.intrinsicContentSize
        tabs.frame = NSRect(x: Self.stripInset, y: ((top + Self.stripHeight - tabsSize.height) * 2).rounded() / 2, width: tabsSize.width, height: tabsSize.height)
        selectAll.frame = NSRect(x: 0, y: top, width: bounds.width, height: Self.selectBarHeight)
        let band = bandHeight
        let field = NSRect(x: 0, y: top + band, width: bounds.width, height: max(bounds.height - top - band, 0))
        for view in lists + empties {
            view.frame = field
        }
    }

    /// The strip's card fill, or Select all's, and its bottom line, and the field under it.
    override func draw(_ dirtyRect: NSRect) {
        let top = min(PageHeaderView.height, bounds.height)
        let strip = NSRect(x: 0, y: top, width: bounds.width, height: bandHeight)
        FabricColor.color(editing ? .draftsSelectBar : .cardBackground).setFill()
        strip.fill()
        FabricColor.color(.paneDivider).setFill()
        NSRect(x: 0, y: strip.maxY - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
        FabricColor.color(.threadsField).setFill()
        NSRect(x: 0, y: strip.maxY, width: bounds.width, height: max(bounds.height - strip.maxY, 0)).fill()
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Select all in the tab strip's place while drafts are chosen, as Slack's: the checkbox and its words, which read
/// "Selected (N)" over a ticked box while some are chosen; a click anywhere on the band chooses every draft while none is
/// chosen and lets them go otherwise. VoiceOver reads it as a checkbox.
private final class DraftsSelectAllBar: FlippedProgrammaticView {
    /// The box's leading edge.
    static let boxInset: CGFloat = 24
    /// The words' leading edge.
    static let wordsInset: CGFloat = 49

    private let box = SlackCheckboxView()
    /// "Select all".
    private let label = NSTextField(labelWithString: L10n.draftsPageSelectAll())
    /// Chooses every draft or none.
    var onToggle: () -> Void = {}
    /// Whether the box is ticked: some draft is chosen.
    var checked: Bool {
        box.checked
    }

    /// Shows `count` drafts chosen: "Select all" over an empty box at none, "Selected (N)" over a ticked one otherwise.
    func show(chosen count: Int) {
        box.checked = count > 0
        let words = count > 0 ? L10n.draftsPageSelected(count: count) : L10n.draftsPageSelectAll()
        guard label.stringValue != words else { return }
        label.stringValue = words
        setAccessibilityLabel(words)
        needsLayout = true
    }

    /// A bar with its box unticked.
    init() {
        super.init(frame: .zero)
        label.font = FabricFont.font(size: 15, weight: .regular, design: .standard)
        label.textColor = FabricColor.color(.bodyText)
        label.hideFromVoiceOver()
        addSubview(box)
        addSubview(label)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(L10n.draftsPageSelectAll())
    }

    /// The box centred on the words' 22 pt line, where Slack's stand.
    override func layout() {
        super.layout()
        label.sizeToFit()
        let height = label.frame.height
        let line: CGFloat = 4
        label.frame = NSRect(x: Self.wordsInset - 2, y: ((line + (22 - height) / 2) * 2).rounded() / 2, width: label.frame.width, height: height)
        let side = SlackCheckboxView.side
        box.frame = NSRect(x: Self.boxInset, y: line + (22 - side) / 2 + 0.5, width: side, height: side)
    }

    /// A click anywhere on the band toggles.
    override func mouseDown(with event: NSEvent) {
        onToggle()
    }

    /// The pointing hand over the band.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// Ticked or not.
    override func accessibilityValue() -> Any? {
        checked ? 1 : 0
    }

    /// VoiceOver's press toggles.
    override func accessibilityPerformPress() -> Bool {
        onToggle()
        return true
    }
}

/// A day's name over its card of sent messages.
private final class DraftsPageDayRowView: NSTableRowView {
    /// The reuse identifier.
    static let reuse = NSUserInterfaceItemIdentifier("draftsPage.day")
    static let height: CGFloat = 52

    private let label = NSTextField(labelWithString: "")

    /// An empty row.
    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        label.font = FabricFont.font(size: 13, weight: .bold, design: .standard)
        label.textColor = FabricColor.color(.bodyText)
        label.setVoiceOverRole(.staticText)
        addSubview(label)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    func show(_ words: String) {
        label.stringValue = words
        needsLayout = true
    }

    /// The words on their line, its top 24 pt down.
    override func layout() {
        super.layout()
        label.sizeToFit()
        let height = label.frame.height
        label.frame = NSRect(x: 34, y: (24 + (16.25 - height) / 2).rounded(), width: min(label.frame.width, max(bounds.width - 54, 0)), height: height)
    }

    /// No selection or fill: the field shows through.
    override func drawBackground(in dirtyRect: NSRect) {}

    /// No selection.
    override func drawSelection(in dirtyRect: NSRect) {}
}

/// A draft's or a sent message's row: its card's fill and edges, the conversation's picture or tile, the conversation's
/// name over the words, the time at the top right, and for a draft the Delete under the pointer.
private final class DraftsPageRowView: NSTableRowView, HoverLook, DrawnTooltips {
    /// The reuse identifier.
    static let reuse = NSUserInterfaceItemIdentifier("draftsPage.card")
    private static let padding: CGFloat = 12
    private static let leadingColumn: CGFloat = 46
    private static let draftLines = 4
    private static let previewFont = FabricFont.font(size: 15, weight: .regular, design: .standard)

    static func textWidth(in width: CGFloat, choosing: Bool) -> CGFloat {
        width - (choosing ? choosingInset : inset) - inset - 2 * padding - leadingColumn
    }

    static func height(for card: DraftsPageCard, width: CGFloat) -> CGFloat {
        let base: CGFloat = (card.draftOffset == 0 ? 69 : 61) + (card.address == nil ? 0 : 22) + (card.contextLine == nil ? 0 : 22)
        let available = width - (card.fileNames.isEmpty ? 0 : 56)
        if let body = card.body, let column = try? LayoutWidth(points: available) {
            return base - 20 + max(20, body.height(at: column))
        }
        let text = ActivityCardGeometry.excerptHeight(card.text, width: available, font: previewFont, limit: CGFloat(draftLines) * 20)
        return base + max(0, text - 20)
    }
    /// The list's inset on each side.
    static let inset: CGFloat = 20
    /// The card's leading edge while drafts are chosen, the checkbox before it.
    static let choosingInset: CGFloat = 45
    /// The corners of a card.
    static let radius: CGFloat = 12

    /// The person's picture of a one-to-one conversation.
    private let avatar = AvatarView(side: 36, surface: .card)
    /// A room's glyph on its tile.
    private let tileGlyph = NSImageView()
    /// "Thread in".
    private let threadIn = NSTextField(labelWithString: L10n.draftsPageThreadIn())
    /// The conversation's name.
    private let name = NSTextField(labelWithString: "")
    private let address = NSTextField(labelWithString: "")
    private let parent = NSTextField(labelWithString: "")
    /// The attachment count on a draft, also the target for inspecting the names.
    private var fileCount: SearchResultPillsView?
    private let words = NSTextField(wrappingLabelWithString: "")
    private var message: MessageTextView?
    private let time = NSTextField(labelWithString: "")
    /// Delete, Edit and Send, framed, under the pointer.
    private let actions = DraftsPageActionGroup()
    /// The element VoiceOver reads and presses.
    private let pressTarget = RowPressTarget()
    /// The checkbox before the card while drafts are chosen.
    private let checkbox = SlackCheckboxView()

    private var card: DraftsPageCard?
    /// The room above the card.
    private var gap: CGFloat = 0
    private var place = DraftsPageCard.Place.alone
    private var isDraft: Bool {
        if case .draft = card?.target { return true }
        return false
    }
    /// Whether the pointer is over the card.
    private var hovered = false
    /// Whether drafts are being chosen.
    private var choosing = false
    /// Opens the card, or chooses it while drafts are chosen.
    var onPress: () -> Void = {}
    var onDelete: () -> Void = {}
    /// Opens the card's draft in its conversation's message box.
    var onEdit: () -> Void = {}
    var onSend: () -> Void = {}

    /// An empty row.
    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        let bold = FabricFont.font(size: 15, weight: .bold, design: .standard)
        for label in [threadIn, name] {
            label.font = bold
            label.textColor = FabricColor.color(.bodyText)
        }
        words.isSelectable = false
        words.isEditable = false
        words.font = Self.previewFont
        words.textColor = FabricColor.color(.listCardDetail)
        parent.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        parent.textColor = FabricColor.color(.draftCardTime)
        address.font = parent.font
        address.textColor = FabricColor.color(.listCardDetail)
        time.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        time.textColor = FabricColor.color(.listCardDetail)
        for label in [threadIn, name, address, parent, words, time] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.hideFromVoiceOver()
        }
        tileGlyph.contentTintColor = FabricColor.color(.bodyText)
        tileGlyph.imageScaling = .scaleNone
        tileGlyph.setAccessibilityElement(false)
        actions.onDelete = { [weak self] in self?.onDelete() }
        actions.onEdit = { [weak self] in self?.onEdit() }
        actions.onSend = { [weak self] in self?.onSend() }
        actions.isHidden = true
        checkbox.isHidden = true
        for view in [checkbox, avatar, tileGlyph, threadIn, name, address, parent, words, time, actions] as [NSView] {
            addSubview(view)
        }
        pressTarget.install(in: self)
        pressTarget.role = .button
        pressTarget.read = { [weak self] in self?.spoken }
        pressTarget.value = { [weak self] in
            guard let self, choosing else { return nil }
            return checkbox.checked ? 1 : 0
        }
        pressTarget.press = { [weak self] in
            self?.onPress()
            return true
        }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The card's part of the row.
    var cardFrame: NSRect {
        let x = choosing ? Self.choosingInset : Self.inset
        let height = max(0, bounds.height - gap)
        return NSRect(x: x, y: gap, width: max(bounds.width - x - Self.inset, 0), height: height)
    }

    /// What VoiceOver reads.
    private var spoken: String? {
        guard let card else { return nil }
        let destination = (card.inThread ? threadIn.stringValue + " " : "") + card.recipient
        let files = card.fileNames.isEmpty ? "" : "\(L10n.searchTabFiles()) (\(card.fileNames.count))"
        return [destination, card.contextLine ?? "", files, card.text, card.time].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Lists the files without opening the draft or taking the keyboard.
    func drawnTooltip(at point: CGPoint) -> (NSView, SlackTooltip)? {
        guard let fileCount, fileCount.frame.contains(convert(point, from: nil)), let card else { return nil }
        return (fileCount, SlackTooltip(L10n.searchTabFiles(), subtitle: card.fileNames.joined(separator: "\n"), placement: .above))
    }

    // A sent card is one destination, including the text, code and avatar.
    // Let the drafts table keep its own editing controls and selection behaviour.
    private lazy var sentPress = PressGesture(face: { [weak self] _ in self?.needsDisplay = true }) { [weak self] in
        self?.onPress()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return isDraft ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !isDraft || super.acceptsFirstMouse(for: event)
    }

    private func insideCard(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        return FormKit.window(of: self) != nil && visibleRect.contains(point) && cardFrame.contains(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard !isDraft else { super.mouseDown(with: event); return }
        sentPress.down(inside: insideCard(event))
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isDraft else { super.mouseDragged(with: event); return }
        sentPress.drag(inside: insideCard(event))
    }

    override func mouseUp(with event: NSEvent) {
        guard !isDraft else { super.mouseUp(with: event); return }
        sentPress.up(inside: insideCard(event))
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        sentPress.cancel()
        message?.show(nil)
    }

    /// The position in the group affects the corners, never the identity of the message.
    func show(_ card: DraftsPageCard, gap: CGFloat, place: DraftsPageCard.Place, people: (any RoomAvatarImages)?) {
        if self.card?.id != card.id {
            offering = false
            sentPress.cancel()
        }
        self.place = place
        self.card = card
        self.gap = gap
        // Keep the recipient legible even when the group scrolls partly out of
        // view. Only the first message needs the portrait and bold heading.
        let first = card.draftOffset == 0
        threadIn.textColor = FabricColor.color(isDraft ? .draftCardName : .bodyText)
        name.textColor = first ? threadIn.textColor : FabricColor.color(.draftCardTime)
        name.font = first ? threadIn.font : parent.font
        words.maximumNumberOfLines = Self.draftLines
        words.lineBreakMode = .byWordWrapping
        words.cell?.truncatesLastVisibleLine = true
        words.textColor = FabricColor.color(isDraft ? .draftCardText : .listCardDetail)
        time.textColor = FabricColor.color(isDraft ? .draftCardTime : .listCardDetail)
        let destination = card.destination
        threadIn.isHidden = !card.inThread
        actions.canSend = !card.needsComposer && !card.reviewOnly
        actions.reviewOnly = card.reviewOnly
        name.stringValue = card.name
        address.isHidden = card.address == nil
        address.toolTip = card.address?.full
        parent.isHidden = card.contextLine == nil
        parent.stringValue = card.contextLine ?? ""
        if card.fileNames.isEmpty {
            fileCount?.removeFromSuperview()
            fileCount = nil
        } else {
            let count = fileCount ?? searchResultPills()
            if fileCount == nil { addSubview(count) }
            count.pills = SearchPageCardView.pills(replies: nil, reactions: [], files: card.fileNames.count)
            fileCount = count
        }
        words.isHidden = card.body != nil
        if card.body != nil {
            if message == nil {
                let view = MessageTextView(displayOnly: true)
                addSubview(view)
                message = view
            }
            if case .sent(let sent) = card.target, case .shown(.message(let item)) = sent.event {
                message?.textRole = item.style == .notice ? .metaText : .bodyText
            } else {
                message?.textRole = .bodyText
            }
        } else {
            message?.removeFromSuperview()
            message = nil
            words.stringValue = card.text
        }
        time.stringValue = card.time
        tileGlyph.image = first ? Self.tileGlyph(of: destination.mark) : nil
        tileGlyph.isHidden = tileGlyph.image == nil
        if first, let person = destination.person {
            avatar.isHidden = false
            avatar.show(person: person, photo: destination.personAvatar, in: destination.room, from: people)
        } else {
            avatar.isHidden = true
            avatar.releasePhoto()
        }
        updateHover()
        needsLayout = true
        needsDisplay = true
    }

    /// The 15 pt hash of a room anyone may join, the padlock of one people must be invited to; none for a person.
    private static func tileGlyph(of mark: ConversationMark) -> NSImage? {
        switch mark {
        case .person: nil
        case .room(.open): IconOutline.channelFilled.image(side: 15)
        case .room(.closed): IconOutline.inlineLock.image(side: 15)
        }
    }

    /// Shows the checkbox while drafts are chosen, ticked when `chosen`, with the card moved after it; drops it otherwise.
    func showChoosing(_ choosing: Bool, chosen: Bool) {
        checkbox.checked = chosen
        guard choosing != self.choosing else { return }
        self.choosing = choosing
        checkbox.isHidden = !choosing
        pressTarget.role = choosing ? .checkBox : .button
        updateHover()
        needsLayout = true
        needsDisplay = true
    }

    /// Shows or drops the hover look; the list's one tracker decides which row has it.
    func showHover(_ on: Bool) {
        guard on != hovered else { return }
        hovered = on
        if !on { offering = false }
        updateHover()
        needsDisplay = true
    }

    private var offering = false

    func nearActions(at point: CGPoint) -> Bool {
        convert(point, from: nil).x >= actions.frame.minX - 10
    }

    func offerActions() {
        guard hovered else { return }
        offering = true
        updateHover()
    }

    /// The draft's actions in the time's place while hovered.
    private func updateHover() {
        let offers = offering && isDraft && !choosing
        if actions.isHidden == offers { needsLayout = true }
        actions.isHidden = !offers
        time.isHidden = offers
        if !offers { actions.resetHover() }
    }

    /// Drafts and Sent use the same columns. Extra lines grow below the controls.
    override func layout() {
        super.layout()
        let card = cardFrame
        let pad = Self.padding
        let side = SlackCheckboxView.side
        let content = card.minX + pad + Self.leadingColumn
        let followUp = (self.card?.draftOffset ?? 0) > 0
        avatar.frame = NSRect(x: card.minX + pad, y: card.minY + (followUp ? 12 : 16), width: 36, height: 36)
        checkbox.frame = NSRect(x: Self.inset, y: avatar.frame.midY - side / 2, width: side, height: side)
        tileGlyph.frame = avatar.frame.insetBy(dx: 10.5, dy: 10.5)
        time.sizeToFit()
        let timeHeight = time.frame.height
        let lineOne = card.minY + (followUp ? 10 : 12)
        time.frame = NSRect(
            x: card.maxX - pad - 2 - time.attributedStringValue.size().width, y: (lineOne + (22.5 - timeHeight) / 2).rounded(),
            width: time.frame.width, height: timeHeight)
        // Only the first line yields to the actions. Keep the message preview in place and unobscured.
        let size = actions.size
        actions.frame = NSRect(
            x: card.maxX - DraftsPageActionGroup.inset - DraftsPageActionGroup.fullWidth,
            y: card.minY + (followUp ? 2 : 4), width: size.width, height: size.height)
        let end = (isDraft ? min(time.frame.minX, actions.frame.minX) : time.frame.minX) - 8
        var x = content - 2
        if !threadIn.isHidden {
            threadIn.sizeToFit()
            threadIn.frame = centred(threadIn, x: x, width: threadIn.frame.width, line: lineOne)
            x = threadIn.frame.maxX
        }
        name.sizeToFit()
        name.frame = centred(name, x: x, width: min(name.frame.width, max(end - x, 0)), line: lineOne)
        let width = max(card.maxX - pad - content + 4, 0)
        var offset: CGFloat = 0
        if let label = self.card?.address {
            address.stringValue = label.text
            if address.intrinsicContentSize.width > width { address.stringValue = label.compact }
            offset += 22
            address.frame = centred(address, x: content - 2, width: width, line: lineOne + offset)
        }
        if !parent.isHidden {
            offset += 22
            parent.frame = centred(parent, x: content - 2, width: width, line: lineOne + offset)
        }
        var previewX = content - 2
        if let fileCount {
            fileCount.frame = NSRect(x: content, y: lineOne + 24 + offset, width: fileCount.intrinsicContentSize.width,
                                     height: ShellCardMetrics.draftAttachmentHeight)
            previewX = fileCount.frame.maxX + 5
        }
        let previewWidth = max(card.maxX - pad - previewX + 2, 0)
        let top = lineOne + 24 + offset
        let foot: CGFloat = followUp ? 5 : 11
        if let message, let body = self.card?.body {
            let width = max(0, card.maxX - pad - content)
            message.frame = NSRect(x: content, y: top, width: width, height: max(0, card.maxY - foot - top))
            message.show((try? LayoutWidth(points: width)).map { body.lines(at: $0) })
        } else {
            words.frame = NSRect(x: previewX, y: top, width: previewWidth, height: max(0, card.maxY - foot - top))
        }
    }

    /// `label`'s frame on Slack's 22.5 pt line at `line`, `width` wide from `x`.
    private func centred(_ label: NSTextField, x: CGFloat, width: CGFloat, line: CGFloat) -> NSRect {
        let height = ceil(label.intrinsicContentSize.height)
        let y = line + (22.5 - height) / 2
        return NSRect(x: x, y: y.rounded(), width: width, height: height)
    }

    /// The card's fill and edges, and a room's tile.
    override func drawBackground(in dirtyRect: NSRect) {
        guard let card = self.card else { return }
        let frame = cardFrame
        let top: CGFloat = place == .alone || place == .first ? Self.radius : 0
        let bottom: CGFloat = place == .alone || place == .last ? Self.radius : 0
        let outer = PageCardPath.make(frame, top: top, bottom: bottom)
        FabricColor.color(isSelected || hovered || sentPress.isPressed ? .listCardHover : .cardBackground).setFill()
        outer.fill()
        if isSelected || sentPress.isPressed {
            let outline = PageCardPath.make(frame.insetBy(dx: 1, dy: 1), top: max(top - 1, 0), bottom: max(bottom - 1, 0))
            FabricColor.color(.focusRing).setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
        let lined = top > 0 ? 1 : 0 as CGFloat
        let inner = PageCardPath.make(
            NSRect(x: frame.minX + 1, y: frame.minY + lined, width: frame.width - 2, height: frame.height - 1 - lined),
            top: max(top - 1, 0), bottom: max(bottom - 1, 0))
        let edges = NSBezierPath()
        edges.append(outer)
        edges.append(inner)
        edges.windingRule = .evenOdd
        FabricColor.color(.listCardEdge).setFill()
        edges.fill()
        drawTile(of: card)
    }

    /// A room's tile in its picture's place.
    private func drawTile(of card: DraftsPageCard) {
        if card.draftOffset == 0 && card.destination.person == nil {
            FabricColor.color(.listCardTile).setFill()
            NSBezierPath(roundedRect: avatar.frame, xRadius: 8, yRadius: 8).fill()
        }
    }

    /// The table has no native highlight. Show which card Return will open, separately from bulk selection.
    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    override func drawSelection(in dirtyRect: NSRect) {}

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Keep Edit and Delete in the same columns even when a message needs review before sending.
private final class DraftsPageActionGroup: ProgrammaticView {
    /// Space between the box's edge and its buttons.
    static let padding: CGFloat = 2
    /// The box's corners.
    static let radius: CGFloat = 4
    static let glyph: CGFloat = 18
    /// The box's inset from the card's trailing edge.
    static let inset: CGFloat = 12
    /// The ring drawn outside the box.
    static let ring: CGFloat = 1
    static let fullWidth = 2 * padding + 3 * IconButtonShape.header.side
    /// The box's size, the ring outside it.
    var size: CGSize {
        let side = IconButtonShape.header.side
        return CGSize(width: 2 * Self.padding + (canSend ? 3 : 2) * side, height: 2 * Self.padding + side)
    }

    /// A draft with missing attachments can be opened or discarded, but has no direct send.
    var canSend = true {
        didSet { buttons.last?.isHidden = !canSend }
    }

    var reviewOnly = false {
        didSet {
            guard oldValue != reviewOnly else { return }
            let button = buttons[1]
            let label = reviewOnly ? L10n.draftsPageReview() : L10n.draftsPageEditDraft()
            button.image = (reviewOnly ? IconOutline.openInWindow : IconOutline.edit).image(side: Self.glyph)
            button.setVoiceOverLabel(label)
            button.toolTip = label
        }
    }

    /// Send has a reserved spot to the right of Edit.
    private let buttons: [IconButton]
    var onDelete: () -> Void = {}
    /// Opens the draft in its conversation's message box.
    var onEdit: () -> Void = {}
    var onSend: () -> Void = {}

    /// The three buttons in their box.
    init() {
        let colours = IconButtonColours(
            ink: FabricColor.color(.directoryDetail), hoverInk: FabricColor.color(.messageActionGlyphHover),
            hover: FabricColor.color(.messageActionHover), pressed: FabricColor.color(.messageActionHover))
        buttons = [
            (IconOutline.trash, L10n.draftsPageDelete()), (IconOutline.edit, L10n.draftsPageEditDraft()),
            (IconOutline.sendOutline, L10n.draftsPageSendDraft()),
        ].map { glyph, label in
            let button = IconButton(image: glyph.image(side: Self.glyph), tint: .directoryDetail, label: label, shape: .header)
            button.colours = colours
            return button
        }
        super.init(frame: .zero)
        for (button, action) in zip(buttons, [#selector(deletePressed(_:)), #selector(editPressed(_:)), #selector(sendPressed(_:))]) {
            button.target = self
            button.action = action
            addSubview(button)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.draftsPageDraftActions())
    }

    /// Drops the buttons' hover as the box hides.
    func resetHover() {
        buttons.forEach { $0.resetHover() }
    }

    /// The buttons side by side inside the padding.
    override func layout() {
        super.layout()
        let side = IconButtonShape.header.side
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: Self.padding + CGFloat(index) * side, y: Self.padding, width: side, height: side)
        }
    }

    /// The box's fill inside its ring.
    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        let ring = NSBezierPath(
            roundedRect: bounds.insetBy(dx: -Self.ring, dy: -Self.ring), xRadius: Self.radius + Self.ring, yRadius: Self.radius + Self.ring)
        ring.append(box)
        ring.windingRule = .evenOdd
        FabricColor.color(.draftCardEdge).setFill()
        ring.fill()
        FabricColor.color(.cardBackground).setFill()
        box.fill()
    }

    /// The ring reaches outside the box.
    override var isOpaque: Bool {
        false
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    @objc private func deletePressed(_ sender: Any?) {
        onDelete()
    }

    @objc private func editPressed(_ sender: Any?) {
        onEdit()
    }

    @objc private func sendPressed(_ sender: Any?) {
        if canSend { onSend() }
    }
}

/// The outline of a card made of rows, as the Drafts & sent and Directories pages draw it.
enum PageCardPath {
    /// A rectangle with `top` corners along its top and `bottom` corners along its bottom, in flipped coordinates.
    static func make(_ rect: NSRect, top: CGFloat, bottom: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.minY + top))
        if top > 0 {
            path.appendArc(withCenter: NSPoint(x: rect.minX + top, y: rect.minY + top), radius: top, startAngle: 180, endAngle: 270)
        }
        path.line(to: NSPoint(x: rect.maxX - top, y: rect.minY))
        if top > 0 {
            path.appendArc(withCenter: NSPoint(x: rect.maxX - top, y: rect.minY + top), radius: top, startAngle: 270, endAngle: 360)
        }
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - bottom))
        if bottom > 0 {
            path.appendArc(withCenter: NSPoint(x: rect.maxX - bottom, y: rect.maxY - bottom), radius: bottom, startAngle: 0, endAngle: 90)
        }
        path.line(to: NSPoint(x: rect.minX + bottom, y: rect.maxY))
        if bottom > 0 {
            path.appendArc(withCenter: NSPoint(x: rect.minX + bottom, y: rect.maxY - bottom), radius: bottom, startAngle: 90, endAngle: 180)
        }
        path.close()
        return path
    }
}

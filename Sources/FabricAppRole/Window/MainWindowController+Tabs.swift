internal import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricRichText
internal import FabricStore
internal import FabricSync
package import FabricUI

/// The conversation header's tabs (DESIGN.md 3.7.3, C35): Messages shows the transcript and the composer, Threads the
/// room's threads list in their place (C54's Threads list), Pins its pinned messages (3.13.7), and Files its photos,
/// videos and documents (3.13.8). Choosing another conversation, or opening one from a link, a search result or a
/// notification, shows its Messages tab. View › Threads chooses the Threads tab as a click on it does.
///
/// The tabs are views of one conversation under one header: the card keeps the header and its tab row where they are on
/// every tab, and only the area under the tab row changes, in one frame (DECISIONS, Motion 2 and 4). A tab the person
/// chooses is a step of the window's history: Back after Threads shows Messages of the same conversation as it was left,
/// and Forward shows Threads again.
extension MainWindowController {
    /// The tabs whose content the window shows: all four, Messages, Threads, Pins and Files.
    static let servedTabs: Set<HeaderTab> = [.messages, .threads, .pins, .files]

    /// Gives the header's tabs their action and the tabs the window serves.
    func configureTabs() {
        (window as? ShellWindow)?.shortcuts.register(
            SearchCallFileShortcuts.openFilesTab,
            isEnabled: { [weak self] in self?.offersConversationTabs == true && self?.header.shows(.files) == true },
            perform: { [weak self] in self?.chooseTab(.files) })
        header.servedTabs = Self.servedTabs
        header.onTab = { [weak self] tab in
            self?.showTab(tab)
        }
        header.onTabChosen = { [weak self] tab in
            self?.chooseTab(tab)
        }
        pane.focusTabContent = { [weak self] content in
            self?.moveFocusToTab(content)
        }
    }

    /// Transfers focus before AppKit reassigns it when the composer or transcript disappears.
    private func moveFocusToTab(_ content: NSViewController) {
        guard let window else {
            return
        }
        let threads = content as? ThreadListViewController
        let restoringReply = threads?.returningInput != nil
        defer {
            threads?.restorePage()
            if let input = incomingTab, let shell = window as? ShellWindow, shell.returningComposer === input {
                if let files = content as? FilesTabViewController, let key = timeline.model?.key {
                    input.resumeFileQuery(in: shell, for: key, files: files)
                } else if !restoringReply {
                    shell.returningComposer = nil
                }
            }
        }
        if let files = content as? FilesTabViewController, files.resumeEditing(in: window) { return }
        if ShellWindow.keyboardNavigation(for: header),
            let index = HeaderTab.allCases.firstIndex(of: header.selectedTab),
            window.makeFirstResponder(header.tabs[index])
        {
            return
        }
        let target: NSView
        switch content {
        case let threads as ThreadListViewController:
            target = threads.table
        case let pins as PinsTabViewController where parts.screenReader.state == .running:
            target = pins.shownCards.first(where: \.canBecomeKeyView) ?? pins.view
        case let files as FilesTabViewController:
            target = files.initialFocus
        default:
            target = content.view
        }
        window.makeFirstResponder(target.isHiddenOrHasHiddenAncestor ? content.view : target)
    }

    /// The tab the conversation card shows.
    package var shownTab: HeaderTab {
        header.selectedTab
    }

    /// The Files tab while it shows (tests and the acceptance checks read it).
    package var filesTab: FilesTabViewController? {
        pane.tabContent as? FilesTabViewController
    }

    /// The Pins tab while it shows (tests and the acceptance checks read it).
    package var pinsTab: PinsTabViewController? {
        pane.tabContent as? PinsTabViewController
    }

    /// The Threads tab's list while it shows (tests and the acceptance checks read it).
    package var threadsTab: ThreadListViewController? {
        pane.tabContent as? ThreadListViewController
    }

    /// Whether the header offers its tabs beyond Messages for the shown conversation: a joined or held conversation
    /// whose header is up (3.7.4), with the account not locked.
    var offersConversationTabs: Bool {
        guard let room = session?.shownRoom, lockedSlots.state == .active, let content = header.content,
            !showsActivityFeedOnly, roomBrowser == nil, newMessage == nil else {
            return false
        }
        return content.conversation == room.rawValue && header.shows(.threads)
    }

    /// The person chose `tab` (a click on it, VoiceOver's press, View › Threads, a tab's key): the header selects it and
    /// shows its content, and the history records it as a step of the shown conversation, so Back shows the tab shown
    /// before and Forward this one again.
    func chooseTab(_ tab: HeaderTab) {
        guard header.shows(tab) else { return }
        if tab != header.selectedTab, let session, let room = session.shownRoom {
            visit(HistoryEntry(account: session.surface.key, room: room, target: HistoryTarget(tab: tab)), leaving: readingPlaces())
        }
        header.select(tab)
        // Choosing the main pane is a change of keyboard destination even
        // when the reply beside it stays visible. Background updates aren't.
        if case .thread = inspector.content, split.isRightCardShown,
           let focused = window?.firstResponder as? NSView, focused.isDescendant(of: threadCard.view) {
            pane.focusChosenTab()
        }
        refreshNavigation()
    }

    /// Whether a history step from `left` to `entry` stays in the conversation shown and only changes its tab: both are
    /// entries of it, and one of them is a tab other than Messages.
    func stepsBetweenTabs(from left: HistoryEntry?, to entry: HistoryEntry) -> Bool {
        guard let left, let session, session.surface.key == entry.account, session.shownRoom == entry.room, left.account == entry.account,
            left.room == entry.room
        else {
            return false
        }
        return left.target.tab != .messages || entry.target.tab != .messages
    }

    /// Selects the tab `entry` was left on, once its conversation shows (a history step into another conversation's tab).
    func selectTabOnArrival(of entry: HistoryEntry) {
        arrivalTab = entry.target.tab == .messages ? nil : entry
    }

    /// Selects the tab a history step into another conversation arrived for, once the header shows that conversation.
    func selectArrivalTab() {
        guard let entry = arrivalTab, let session, session.surface.key == entry.account, session.shownRoom == entry.room,
            header.content?.conversation == entry.room.rawValue
        else {
            return
        }
        arrivalTab = nil
        header.select(entry.target.tab)
    }

    /// Presents the chosen tab immediately and lets its local snapshot populate it.
    private func showTab(_ tab: HeaderTab) {
        if let input = incomingTab, let shell = window as? ShellWindow, shell.returningComposer === input {
            shell.returningComposer = nil
        }
        if tab != .threads { header.threadJump = nil }
        dismissMessagePickers()
        if search?.previewing != true { searchField.giveWay() }
        if tab != .threads, let threads = threadsTab, let preparedTabs,
           threads.model?.room == preparedTabs.key.room {
            self.preparedTabs?.threadPlace = nil
            if let editor = threads.replyComposer, !editor.textView.string.isEmpty || !editor.attachments.isEmpty || editor.pollDraft != nil {
                editor.keepDraftNow()
                self.preparedTabs?.threadPlace = threads.pagePlace
            }
        }
        if tab != .files, let files = filesTab, let key = timeline.model?.key, preparedTabs?.key == key,
            files.model.room == key.room, files.model.holdForReopening()
        {
            preparedTabs?.files = files.model
        }
        switch tab {
        case .messages:
            pane.showTabContent(nil)
        case .threads:
            showThreadsTab()
        case .pins:
            showPinsTab()
        case .files:
            showFilesTab()
        }
        // An outgoing tab can stay visible for a frame. It should not keep
        // the keyboard, especially when the room composer contains a draft.
        if pane.tabWaits, let shell = window as? ShellWindow, shell.returningComposer == nil,
           shell.firstResponder === shell || (shell.firstResponder as? NSView)?.isDescendant(of: pane.view) == true {
            var destination = tab == .files ? timeline.model?.key : nil
            if let threads = threadsTab, let root = threads.returningTo?.reply, let key = timeline.model?.key,
               !ShellWindow.keyboardNavigation(for: header) {
                destination = TimelineKey(account: key.account, room: key.room, thread: .thread(root: root))
            }
            let input = ReturningComposer(navigation: navigationTicket, draft: destination, reply: pane.composer?.textView)
            if destination != nil { threadsTab?.returningInput = input }
            incomingTab = input
            shell.returningComposer = input
            pane.focusChosenTab()
        }
    }

    /// Shows the Messages tab again: another conversation, or a destination in the same one, is shown (3.7.3).
    func showMessagesTab() {
        guard header.selectedTab != .messages || pane.tabContent != nil else {
            return
        }
        header.select(.messages)
    }

    /// Coalesce the initial history import into one refresh of the current room's covered tabs.
    func historySyncCompleted(in session: AccountSession) {
        guard self.session === session, lockedSlots.state == .active, let preparedTabs,
            timeline.model?.key == preparedTabs.key, !publisher.showsSearchPreview else { return }
        preparedTabs.threads?.refreshPreparation()
        preparedTabs.files?.refreshPreparation()
    }

    /// Once Messages can be read, prepare the other tabs. Reuse the last room's local
    /// queries on a round trip, checking their commit mailboxes before reuse.
    func prepareConversationTabs() {
        guard let session, let key = timeline.model?.key, session.surface.key == key.account, session.shownRoom == key.room,
              key.thread == .main, lockedSlots.state == .active, !publisher.showsSearchPreview,
              preparedTabs?.key != key else { return }
        let returning = previousTabs?.key == key ? previousTabs : nil
        previousTabs = preparedTabs
        returning?.threads?.refreshPreparation()
        returning?.files?.refreshPreparation()
        let formatter = TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale)
        preparedTabs = PreparedConversationTabs(
            key: key,
            threads: returning?.threads ?? makeThreadsModel(for: key.room, in: session, preparing: true, place: returning?.threadPlace),
            files: returning?.files ?? GalleryModel(
                context: galleryContext(in: session, formatter: formatter), room: key.room, defersHistory: true, includesLinks: true),
            threadPlace: returning?.threadPlace)
    }

    private func makeThreadsModel(
        for room: RoomId, in session: AccountSession, preparing: Bool = false, place: ThreadsPagePlace? = nil
    ) -> ThreadListModel {
        let surface = session.surface
        return ThreadListModel(
            scope: .room(room), own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key),
            reader: surface.readers, feed: surface.feed, scheduler: scheduler,
            formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale), history: surface.threads,
            events: surface.events, clock: parts.time.continuous, cardReplies: ThreadListViewController.cardReplies, defersHistory: preparing,
            expandedReplies: place?.expanded ?? [:])
    }

    private func galleryContext(in session: AccountSession, formatter: TimeFormatter) -> GalleryContext {
        let surface = session.surface
        return GalleryContext(
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), reader: surface.readers,
            feed: surface.feed, scheduler: scheduler, pagination: surface.pagination, eviction: surface.media.repository, formatter: formatter)
    }

    /// The Threads tab: the shown room's threads, most recently active first, the server's thread list fetched through
    /// the lease for what the store does not hold; choosing one opens it in the thread card beside the list (C54).
    private func showThreadsTab() {
        guard let session, let room = session.shownRoom else {
            return
        }
        if let shown = threadsTab, shown.model?.room == room {
            return
        }
        let conversation = TimelineKey(account: session.surface.key, room: room, thread: .main)
        let services = ThreadsTabRowServices(
            account: session.surface.key, textLayout: textLayout, people: TimelinePeoplePhotos(source: peoplePhotos), room: { _ in room },
            title: { [weak self] in self?.header.content?.name ?? "" }, now: { [time = parts.time] in time.mac.now() },
            media: TimelineMediaInterest(source: mediaInterest))
        let threads = ThreadListViewController(
            scheduler: scheduler, locale: parts.locale, rows: services, clock: parts.time.continuous, formatting: parts.formatting
        ) { [weak self] root in
            self?.openThread(root, in: conversation)
        }
        header.threadJump = nil
        threads.onNewReplies = { [weak self, weak threads] button in
            guard let self, let threads, threadsTab === threads else { return }
            header.threadJump = button
        }
        configureThreadRows(in: threads, session: session)
        threads.openLink = { [weak self] target, timeline in self?.pane.open(target, in: timeline) }
        threads.copyLink = { [weak self] root in
            self?.pane.copyLink(to: root, in: room)
        }
        // A card's reply box is the thread's own composer; the panel showing that thread keeps it (one per thread).
        threads.makeReplyComposer = { [weak self] root, handles in
            self?.threadsTabReplyComposer(root, in: room, handles: handles)
        }
        threads.replied = { [weak self] root, event in
            self?.markThreadReadAfterCardReply(root, at: event, in: room)
        }
        // A click on a card's message opens its thread at that message; a click on its time goes to it in the conversation.
        threads.openThreadAt = { [weak self] root, event in
            self?.openThreadEvent(event, root: root, in: conversation)
        }
        let account = session.surface.key
        threads.goToMessage = { [weak self] event in
            self?.showPinnedMessage(event, in: room, of: account)
        }
        threads.act = { [weak self] action, item, _, anchor in
            self?.actOnCardMessage(action, item, anchor: anchor, in: conversation)
        }
        threads.repliesNotificationItem = { [weak self] root in
            await self?.repliesNotificationItem(root: root, in: conversation)
        }
        threads.performRowAction = { [weak self] action, item, root in
            self?.actOnCardMessage(action, item, anchor: nil, root: root, in: conversation)
        }
        let place = preparedTabs?.key == conversation ? preparedTabs?.threadPlace : nil
        let model: ThreadListModel
        if let preparedTabs, preparedTabs.key == conversation, let prepared = preparedTabs.threads {
            model = prepared
            self.preparedTabs?.threads = nil
            model.openPrepared(through: session.surface.threads)
        } else {
            model = makeThreadsModel(for: room, in: session, place: place)
        }
        threads.show(model)
        threads.showPanel(inspector.content)
        if let place, let root = place.reply, threads.panelRoot != root,
           threads.replyDrafts[TimelineKey(account: account, room: room, thread: .thread(root: root))] != nil {
            threads.returningTo = place
        }
        pane.showTabContent(threads)
    }

    /// The room tab and the cross-room Threads list both use each card's own room for actions and receipts.
    func configureThreadRows(in threads: ThreadListViewController, session: AccountSession) {
        let surface = session.surface
        let account = surface.key
        threads.replyHost = pane
        threads.prepareReplyPreview = { [weak self, weak session, weak threads] preview in
            let key = preview.draft.key
            guard key.account == account, case .thread(let root) = key.thread,
                !MentionExtractor.mentions(in: preview.draft.document).users.isEmpty else { return }
            let feed = surface.feed
            let revision = feed.latestPublished
            self?.tasks.spawn { [weak preview] in
                guard let handles = await session?.replyMentionHandles(for: key), !handles.isEmpty,
                      let preview, feed.latestPublished == revision else { return }
                if preview.showMentionHandles(handles, whileCurrent: { feed.latestPublished == revision }), threads?.replyingIn != root {
                    threads?.replyHeightChanged(root)
                }
            }
        }
        threads.showReplyDrafts(session.replyDrafts)
        threads.replySurface.draftDestinations = session.draftDestinations
        threads.replySurface.openDrafts = pane.composerSurface.openDrafts
        threads.replySurface.choose = pane.composerSurface.choose
        threads.replySurface.attachmentLimit = pane.composerSurface.attachmentLimit
        threads.replySurface.attachmentLimitReason = pane.composerSurface.attachmentLimitReason
        threads.accountCapabilities = { [weak session] in session?.capabilities.current ?? .member }
        threads.makeRoomRules = { [weak session] room in session?.roomCapabilities(of: room) }
        threads.react = { [weak self] interaction, item, room, anchor in
            self?.interact(interaction, on: item, in: TimelineKey(account: account, room: room, thread: .main), anchor: anchor)
        }
        let today = ClockTranscriptDay(clock: parts.echoClock)
        threads.receiptToday = { today.today() }
        threads.receiptScope = { [weak session] in session?.ui }
        threads.receiptReader = { key in
            MessageReadersReading(room: key.room, thread: key.thread, account: surface.account.userId, readers: surface.readers)
        }
        threads.receiptChanges = { RoomReceiptChanges(room: $0, feed: surface.feed) }
        threads.openReceiptProfile = { [weak self] user, room in
            self?.showProfile(user, of: surface.key, in: room)
        }
        threads.showsMessageReceipts = parts.preferences.showsMessageReceipts
    }

    /// The Files tab (DESIGN.md 3.13.8): the shown room's photos, videos and documents from the gallery query, a photo or
    /// a video opened in the media viewer (C71), a document in Quick Look over the tab's documents. An item's Save… goes through
    /// the save panel as a message's does, Copy Image and Copy Link write the window's pasteboard as the message menu's
    /// do, Forward… asks for a conversation as the message menu's does and is offered while the account's forward reach
    /// says one qualifies, Share offers the system's services over the original, fetched and decrypted only when one asks
    /// for it, Show in Conversation shows the message as a pin does, and a file dragged out is written where the drop
    /// asks, fetched and decrypted only then. Showing it reads the store and asks
    /// for history; the timeline is set aside meanwhile, so no read receipt goes out for the messages its files came
    /// from.
    private func showFilesTab() {
        guard let session, let room = session.shownRoom else {
            return
        }
        if let shown = filesTab, shown.model.account == session.surface.key, shown.model.room == room {
            return
        }
        let surface = session.surface
        let account = surface.key
        let formatter = TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale)
        let key = TimelineKey(account: account, room: room, thread: .main)
        let place = history.current.flatMap { entry -> FilesTabPlace? in
            guard entry.account == account, entry.room == room, entry.target.tab == .files else { return nil }
            return entry.files
        }
        let depth = place?.depth ?? .initial
        let model: GalleryModel
        if depth == .initial, let held = session.heldFiles, held.account == account, held.room == room {
            model = held
            session.heldFiles = nil
            model.openPrepared()
        } else if depth == .initial, let preparedTabs, preparedTabs.key == key, let prepared = preparedTabs.files {
            model = prepared
            self.preparedTabs?.files = nil
            model.openPrepared()
        } else {
            model = GalleryModel(context: galleryContext(in: session, formatter: formatter), room: room,
                                 startImmediately: true, includesLinks: true, depth: depth)
        }
        let reach = session.forwardReach()
        let actions = FilesTabActions(
            open: { [weak self] entries, index in self?.openFilesTabItem(entries, at: index, room: room, account: account) },
            shareItem: { [weak self] entry in self?.shareMenuItem(for: entry, account: account) },
            save: { [weak self] entry in self?.saveMedia(entry, account: account) },
            forward: { [weak self] entry in self?.forwardEvent(entry.id, in: TimelineKey(account: account, room: room, thread: .main)) },
            show: { [weak self] entry in self?.showPinnedMessage(entry.id, in: room, of: account) },
            copyImage: { [weak self] entry in self?.copyImage(entry, account: account) },
            copyLink: { [weak self] entry in self?.pane.copyLink(to: entry.id, in: room) },
            canForward: { reach.map { $0.current != .unreachable } ?? false },
            writeFile: { [weak self] entry, destination, finished in
                guard let self else {
                    return finished(.failed)
                }
                self.writeMedia(entry, account: account, to: destination, finished: finished)
            }, openURL: { [weak self] url in
                if case .link(let target, _) = RichInline.link(url, [.text(url.rawValue)]) {
                    self?.openMessageLink(target)
                }
            })
        let files = FilesTabViewController(
            model: model, files: surface.media.repository, limit: downloadLimit,
            formatter: formatter, today: timeline.environment.today, clock: parts.clock, actions: actions,
            originals: session.mediaOpener.originalActivity, returning: place)
        pane.showTabContent(files)
        if let window = window as? ShellWindow {
            files.installShortcuts(in: window)
        }
    }

    /// Follows the pinned messages of `room` in `session`'s account (none without one), unless they are followed already:
    /// the header's Pins tab shows their count from the first displayable pin on (3.7.3), and the tab lists them.
    func followPins(of room: RoomId?, in session: AccountSession?) {
        guard let room, let session else {
            shownPins = nil
            header.pinCount = nil
            return
        }
        let surface = session.surface
        if let shownPins, shownPins.account == surface.key, shownPins.model.room == room {
            return
        }
        let model = PinnedListModel(
            room: room, own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), reader: surface.readers,
            feed: surface.feed, scheduler: scheduler, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale), events: surface.events,
            clock: parts.time.continuous)
        shownPins = ShownPins(account: surface.key, model: model)
        header.pinCount = nil
        followPinCount(of: model)
    }

    /// Gives the header the count of `model`'s displayable pins, and again at each change while it is the shown one.
    private func followPinCount(of model: PinnedListModel) {
        let count = withObservationTracking {
            model.content.displayed?.count
        } onChange: { [weak self, weak model] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak model] in
                    guard let self, let model, self.shownPins?.model === model else {
                        return
                    }
                    self.followPinCount(of: model)
                }
            }
        }
        header.pinCount = count
    }

    /// The Pins tab (DESIGN.md 3.13.7): the shown room's pinned messages in the list's order, each drawn by the
    /// transcript's row view over the window's text layout, media and people's pictures. A pin goes to its message as a
    /// link to it does (`showStoredEvent`), which flashes as a search result does; Unpin edits the list through the
    /// account's pins as the message menu's Unpin does; Copy Link copies the message's permalink as the message menu's
    /// does. Showing it reads the store and fetches pins by ID; the timeline is set aside meanwhile, so no read receipt
    /// goes out.
    private func showPinsTab() {
        guard let session, let room = session.shownRoom else {
            return
        }
        followPins(of: room, in: session)
        guard let pins = shownPins?.model else {
            return
        }
        if let shown = pinsTab, shown.model === pins {
            return
        }
        let account = session.surface.key
        let conversation = TimelineKey(account: account, room: room, thread: .main)
        let rows = PinsTabRows(
            timeline: conversation, textLayout: textLayout, media: TimelineMediaInterest(source: mediaInterest),
            people: TimelinePeoplePhotos(source: peoplePhotos), locale: parts.locale, today: ClockTranscriptDay(clock: parts.echoClock))
        let tab = PinsTabViewController(
            model: pins, rows: rows, scheduler: scheduler, clock: parts.time.continuous,
            open: { [weak self] event in self?.showPinnedMessage(event, in: room, of: account) },
            unpin: { [weak self] event in self?.editPins(event, .unpin, in: conversation) },
            copyLink: { [weak self] event in self?.pane.copyLink(to: event, in: room) },
            copyText: { [weak self] item in self?.pane.copyText(of: item) },
            act: { [weak self] action, item, anchor in self?.actOnCardMessage(action, item, anchor: anchor, in: conversation) })
        tab.rules = session.roomCapabilities(of: room)
        tab.accountCapabilities = { [weak session] in session?.capabilities.current ?? .member }
        tab.react = { [weak self] interaction, item, anchor in
            self?.interact(interaction, on: item, in: conversation, anchor: anchor)
        }
        tab.offered = { [weak self] item in self?.timeline.offeredActions(for: item) ?? [] }
        tab.repliesNotificationItem = { [weak self] event in await self?.repliesNotificationItem(root: event, in: conversation) }
        pane.showTabContent(tab)
    }

    /// A hover bar cell or a menu item of a Pins or Threads card on `item` of `conversation`, in the thread of `root` when
    /// the item is a reply: Add Reaction asks from the cell, Reply in Thread opens the message's thread beside the tab,
    /// Forward… offers the conversations, Reply and Edit message show the message in the Messages tab, as a link to it
    /// does, and begin there; the menu's other actions act where the card is, as the transcript's do.
    func actOnCardMessage(_ action: TimelineRowAction, _ item: TimelineItem, anchor: NSView?, root: EventId? = nil, in conversation: TimelineKey) {
        guard let event = item.shownEvent else {
            return
        }
        let timeline = root.flatMap { $0 == event ? nil : TimelineKey(account: conversation.account, room: conversation.room, thread: .thread(root: $0)) } ?? conversation
        switch action {
        case .open, .saveToFile:
            guard case .media(let entry) = item.content else { return }
            if action == .open { openMedia(entry, in: timeline) }
            else { saveMedia(entry, in: timeline) }
        case .react:
            react(to: event, in: conversation, anchor: anchor)
        case .forward:
            forwardEvent(event, in: conversation)
        case .replyInThread:
            switch TimelineRowAction.threadReply(on: item, in: .main) {
            case .newThread(let root), .withinThread(let root, _): openThread(root, in: conversation)
            case .withheld: break
            }
        case .edit:
            let ticket = startNavigation()
            tasks.spawn { [weak self] in
                await self?.showStoredEvent(event, in: conversation.room, of: conversation.account, navigation: ticket, landing: .edit)
            }
        case .reply:
            tasks.spawn { [weak self] in
                await self?.showStoredEvent(event, in: conversation.room, of: conversation.account)
                self?.pane.perform(action, on: item, in: timeline)
            }
        case .copy:
            pane.copyText(of: item)
        case .copyLink:
            pane.copyLink(to: event, in: conversation.room)
        case .pin:
            editPins(event, .pin, in: conversation)
        case .unpin:
            editPins(event, .unpin, in: conversation)
        case .delete:
            pane.delete(event, timeline)
        case .viewSource:
            pane.showSource(event, timeline)
        case .report:
            pane.reportEvent(event, timeline)
        case .markUnreadFromHere:
            pane.markUnreadFrom(event, conversation)
        default:
            break
        }
    }

    /// Shows `event` of `room` as a link to it shows it: the Messages tab, the conversation around the event (or its
    /// thread beside it), and the event's flash (3.13.7).
    func showPinnedMessage(_ event: EventId, in room: RoomId, of account: AccountKey, fromPage source: NSViewController? = nil) {
        let fromRoom = session?.surface.key == account && session?.shownRoom == room
        let origin = source ?? (fromRoom ? pane.tabContent : nil)
        let ticket = startNavigation(keepingRoomBrowser: source != nil)
        tasks.spawn { [weak self] in
            // The navigation owns the flash. Starting another one would cancel the scroll before it lands.
            await self?.showStoredEvent(event, in: room, of: account, navigation: ticket, fromPage: origin)
        }
    }
}

/// The pinned messages the window follows: the shown conversation's, in its account.
struct ShownPins {
    let account: AccountKey
    let model: PinnedListModel
}

/// The local first reads for the tabs of the current conversation.
struct PreparedConversationTabs {
    let key: TimelineKey
    var threads: ThreadListModel?
    var files: GalleryModel?
    var threadPlace: ThreadsPagePlace?
}

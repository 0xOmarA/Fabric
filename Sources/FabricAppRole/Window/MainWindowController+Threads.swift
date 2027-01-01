package import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricNotify
internal import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import FabricUI
internal import FabricWork

/// What a conversation notification opens in its room.
enum NotifiedConversationTarget {
    /// The current end of the conversation, for a group of messages.
    case liveEnd
    /// A specific message in the main timeline or a thread.
    case message(EventId, ThreadSelection)
    /// The room is available but the notification's message is gone.
    case unavailableMessage
}

/// The thread card and the rows' interactions (DESIGN.md C49 to C54): a reaction pill or emoji toggles the account's
/// reaction, Add Reaction opens the picker, the replies bar and Reply in Thread open the thread card beside the
/// conversation, and a reply's quote shows its original.
extension MainWindowController {
    func discardPreparedThreads() {
        threadOpeningPreparation?.cancel()
        threadOpeningPreparation = nil
        preparedThreadOpenings.removeAll()
    }

    /// Reads a few visible threads ahead of a click, with the store latch keeping their first pages current.
    func prepareVisibleThreads(_ roots: [EventId]) {
        threadOpeningPreparation?.cancel()
        threadOpeningPreparation = nil
        guard let session, let conversation = timeline.model?.key, conversation.thread == .main,
              session.shownRoom == conversation.room, !publisher.showsSearchPreview, lockedSlots.state == .active else { return }
        preparedThreadOpenings.removeAll { !$0.isCurrent || $0.key.account != conversation.account }
        guard !roots.isEmpty else { return }
        let clock = OpenedClock.continuous(of: parts.time)
        threadOpeningPreparation = tasks.spawnCancellable { [weak self, weak session] in
            guard (try? await clock.sleep(for: .milliseconds(50))) != nil, !Task.isCancelled,
                  self?.timeline.model?.key == conversation else { return }
            self?.threadCard.loadViewIfNeeded()
            for root in roots {
                guard !Task.isCancelled, self?.timeline.model?.key == conversation else { return }
                let thread = ThreadSelection.thread(root: root)
                let key = TimelineKey(account: conversation.account, room: conversation.room, thread: thread)
                guard self?.preparedThreadOpenings.contains(where: { $0.key == key && $0.isCurrent }) == false else { continue }
                guard let opening = await session?.prepareOpening(of: conversation.room, at: .liveEnd, thread: thread, speculative: true),
                      !Task.isCancelled, let self, self.timeline.model?.key == conversation else { continue }
                let width = self.split.isRightCardShown ? self.shell.rightCard.card.frame.width : self.split.rightCardOpeningWidth
                await self.threadCard.timeline.prepareOpening(opening, cardWidth: width)
                guard !Task.isCancelled, opening.isCurrent, self.timeline.model?.key == conversation else { continue }
                self.preparedThreadOpenings.remember(opening)
            }
        }
    }

    /// Connects the thread card to the window: its actions fall back to the pane, which acts on its rows while the card
    /// is drawn (beside the conversation or the Threads tab), its composer's host calls too, and its close button and
    /// Escape close it.
    func configureThreadCard() {
        for feed in [timeline, threadCard.timeline] {
            feed.willFollowOriginal = { [weak self] event, key in
                guard let self else { return }
                _ = self.startNavigation()
                self.visit(HistoryEntry(account: key.account, room: key.room, target: .message(event)), leaving: self.readingPlaces())
                self.refreshNavigation()
            }
        }
        threadCard.pane = pane
        pane.replyCard = threadCard
        pane.drawsThread = { [weak self] key in
            guard let self, self.lockedSlots.state == .active,
                let card = self.threadCard.timeline.model?.key, card == key, self.split.isRightCardShown
            else {
                return false
            }
            return !self.threadCard.timeline.view.isHiddenOrHasHiddenAncestor
        }
        threadCard.onClose = { [weak self] in
            self?.closeThread()
        }
        threadCard.onMore = { [weak self] anchor in
            self?.showThreadRootMenu(from: anchor)
        }
        threadCard.timeline.onOriginalUnreachable = { [weak self] _, why in
            let words = switch why {
            case .notFound: AppCopy.originalUnreachable
            case .notLoaded: AppCopy.originalNotLoaded
            }
            self?.session?.ui.inform(words, on: self?.window)
        }
    }

    /// Handles a row's interaction in `timeline`.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        switch (interaction, item.shownEvent) {
        case (.toggleReaction(let key), let event?):
            let actions = session.actions
            let ui = session.ui
            tasks.spawn { [weak self] in
                let removal = await PressRecording.record(.reaction, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                    try await actions.toggleReaction(on: event, in: timeline.room, key: key)
                }
                if case .some(.some(let removal)) = removal {
                    await MainWindowController.sayRefusal(of: removal, removed: .reaction, actions: actions) { ui.inform($0, detail: $1, on: self?.window) }
                }
            }
        case (.addReaction, let event?):
            react(to: event, in: timeline, anchor: anchor)
        case (.openThread, let event?):
            // The replies line under the message was clicked: it keeps its place as the panel opens (Motion rule 5).
            openThread(event, in: timeline, jump: nil, rootAnchor: anchor is RepliesBarView ? .repliesLine : .top)
        case (.showOriginal(let original), .some):
            showOriginal(original, of: item, in: timeline)
        case (.openLinkPicture(let picture), .some):
            openLinkPicture(picture, in: timeline, drawn: (anchor as? LinkPreviewCardView)?.card?.image?.image)
        case (.vote(let answer, let selected), let event?):
            guard case .poll(let poll) = item.content, !poll.hasEnded else { return }
            changeVote((answer, selected), on: event, poll: poll, in: timeline.room, session: session)
        case (.pollDetails, let event?):
            showPollDetails(of: item, event: event, in: timeline, anchor: anchor)
        case (_, nil):
            return
        }
    }

    /// Show Original on a reply `item` of `timeline` whose original neither card shows: an original inside a thread
    /// opens the thread card at it, since the conversation hides thread replies; any other is opened as a link to it
    /// would be (`showEvent`), which finds a thread the quote did not know of, the original not being stored yet
    /// (DESIGN.md 3.9).
    private func showOriginal(_ original: EventId, of item: TimelineItem, in timeline: TimelineKey) {
        guard case .to(let quote) = item.content.reply, quote.event == original, let root = quote.thread else {
            showEvent(original, in: timeline.room, of: timeline.account, thread: .main)
            return
        }
        openThreadEvent(original, root: root, in: TimelineKey(account: timeline.account, room: timeline.room, thread: .main), flash: true)
    }

    /// A notification opens the conversation itself, including when Activity covers the timeline or Preferences is up.
    func showNotifiedConversation(_ room: RoomId, of account: AccountKey, target: NotifiedConversationTarget) {
        dismissPreferences()
        dropLinkSheets()
        if let session, session.surface.key == account {
            openNotifiedConversation(room, in: session, target: target)
            return
        }
        let ticket = startNavigation()
        let opener = openAccount
        tasks.spawn { [weak self] in
            let opening = await opener(account)
            guard let self, let session = self.showDestination(opening, of: account, navigation: ticket) else { return }
            self.openNotifiedConversation(room, in: session, target: target)
        }
    }

    /// Gives the normal message landing a visible transcript before it starts scrolling or flashing.
    private func openNotifiedConversation(_ room: RoomId, in session: AccountSession, target: NotifiedConversationTarget) {
        leaveActivityForConversation(in: session)
        let account = session.surface.key
        switch target {
        case .message(let event, let thread):
            showEvent(event, in: room, of: account, thread: thread)
        case .liveEnd:
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), interactive: true)
        case .unavailableMessage:
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room)) { [weak self] _ in
                self?.refuse(.messageNotFound)
            }
        }
    }

    /// Opens `event` of `room` of `account`: a notification, a search result, a permalink (DESIGN.md 3.8.6, 3.9). An
    /// event in a thread shows the conversation around the thread's root with the thread card open at the event, since
    /// the conversation hides thread replies; any other event centres the conversation on it. A thread `thread` names
    /// is taken as it is; for `.main` the store says where the event sits, and an event it does not hold yet is looked
    /// at again once the conversation's focus has placed it.
    func showEvent(_ event: EventId, in room: RoomId, of account: AccountKey, thread: ThreadSelection, navigation: Int? = nil,
                   focusConversation: Bool = true) {
        let record = NavigationRecord.event(account, room, event)
        let ticket = navigation ?? startNavigation()
        if case .thread(let root) = thread {
            showThreadEvent(event, root: root, in: room, of: account, record: record, navigation: ticket, landing: .flash,
                            focusConversation: focusConversation)
            return
        }
        tasks.spawn { [weak self] in
            await self?.showStoredEvent(event, in: room, of: account, navigation: ticket)
        }
    }

    /// `showEvent` for an event whose thread the caller does not know: returns once the window shows the event's room. The
    /// navigation is numbered `navigation`, the one the caller started before waiting itself, else a new one; it lands
    /// only while it is still the person's latest (`isLatestNavigation(_:)`).
    func showStoredEvent(
        _ event: EventId, in room: RoomId, of account: AccountKey, navigation: Int? = nil, landing: MessageLanding = .flash,
        fromPage source: NSViewController? = nil
    ) async {
        let record = NavigationRecord.event(account, room, event)
        let ticket = navigation ?? startNavigation()
        guard let session = await session(of: account, navigation: ticket) else {
            Log.ui.notice("an event's destination named an account whose store cannot be read")
            return
        }
        let readers = session.surface.readers
        let placement = await Self.placement(of: event, in: room, readers: readers)
        guard isLatestNavigation(ticket) else {
            return
        }
        // Keep the list visible until the local page around the message is ready.
        // A tab change can supersede this request without starting a navigation.
        var prepared: PreparedTimelineOpening?
        if let source {
            if case .main(let target) = placement {
                let key = TimelineKey(account: account, room: room, thread: .main)
                if timeline.model?.key == key, timeline.jumpRow(of: target) != nil {
                    await timeline.prepareLanding(at: target)
                } else {
                    prepared = await session.prepareOpening(of: room, at: .around(target))
                }
            }
            guard isLatestNavigation(ticket), self.session === session, lockedSlots.state == .active, isSignedIn(account),
                (draftsPage === source && draftsPage?.tab == .sent) || threadsPage === source
                    || (pane.tabContent === source && session.shownRoom == room) else { return }
            closeRoomBrowser()
        }
        switch placement {
        case .thread(let root, let target):
            showThreadEvent(target, root: root, in: room, of: account, record: record, navigation: ticket, landing: landing)
        case .main(let target):
            let key = TimelineKey(account: account, room: room, thread: .main)
            if landing != .select, timeline.model?.key == key, self.session === session, lockedSlots.state == .active, isSignedIn(account),
               timeline.jumpRow(of: target) != nil {
                let leaving = readingPlaces()
                // Keep spatial context when following a link in view. A tab or a
                // separate page has no visible scroll position to travel from.
                let animate = source == nil && !timeline.view.isHiddenOrHasHiddenAncestor
                showMessagesTab()
                if timeline.jumpRow(of: target) != nil {
                    visit(HistoryEntry(account: account, room: room, target: .message(target)), leaving: leaving)
                    parts.recording.record(.navigated(record))
                    if landing == .edit {
                        timeline.editOriginal(target)
                    } else {
                        timeline.jumpToLoadedMessage(target, animated: animate) { [recording = parts.recording] in
                            recording.record(.eventShown(room: room, event: target))
                        }
                    }
                    refreshNavigation()
                    return
                }
            }
            show(
                room, of: account, anchor: .around(target), thread: .main, record: record, navigation: ticket,
                interactive: prepared != nil, prepared: prepared
            ) { [weak self] _ in
                // The message landed on flashes for its second, then shows nothing of it (DESIGN C40).
                guard let self, self.timeline.model?.key == key else { return }
                if landing == .edit { self.timeline.editOriginal(target) }
                else if landing == .flash { self.timeline.flashSearchResult(target, marks: []) }
            }
        case .notStored:
            guard landing != .edit else { refuse(.messageNotFound); return }
            show(room, of: account, anchor: .around(event), thread: .main, record: record, navigation: ticket) { [weak self] _ in
                guard let self, let model = self.timeline.model, model.room == room else {
                    return
                }
                if landing == .flash {
                    self.timeline.flashSearchResult(event, marks: [])
                }
                self.finishMessageLanding(event, model: model, readers: readers, navigation: ticket, flash: landing == .flash)
            }
        case .wrongRoom:
            refuse(.messageNotFound)
        }
    }

    /// Shows the conversation of `room` around `root` and opens its thread in the card at `event`.
    func showThreadEvent(
        _ event: EventId, root: EventId, in room: RoomId, of account: AccountKey, record: NavigationRecord, navigation: Int, landing: MessageLanding,
        focusConversation: Bool = true,
        openings: (parent: PreparedTimelineOpening?, replies: PreparedTimelineOpening?) = (nil, nil)
    ) {
        let key = TimelineKey(account: account, room: room, thread: .main)
        let jump = ThreadCardJump(event: event, landing: landing, focusConversation: focusConversation, focusComposer: focusConversation)
        if let session, session.surface.key == account, session.shownRoom == room, session.shownThread == .main,
            timeline.model?.key == key, isSignedIn(account) {
            if activitySourceShown {
                visit(HistoryEntry(account: account, room: room, target: .message(event)), leaving: readingPlaces())
                refreshNavigation()
            }
            showMessagesTab()
            parts.recording.record(.navigated(record))
            openThread(root, in: key, jump: jump, navigation: navigation, openings: openings)
        } else {
            show(room, of: account, anchor: .liveEnd, thread: .main, record: record, navigation: navigation,
                 focusConversation: focusConversation, interactive: openings.parent != nil, prepared: openings.parent) { [weak self] _ in
                self?.openThread(root, in: key, jump: jump, navigation: navigation, openings: openings)
            }
        }
    }

    /// Opens the thread of `root` and brings `event` into view once the card shows.
    func openThreadEvent(_ event: EventId, root: EventId, in conversation: TimelineKey, flash: Bool = false) {
        openThread(root, in: conversation, jump: ThreadCardJump(event: event, landing: flash ? .flash : .select))
    }

    /// Once focus placed a fetched message, follows a thread reply into its card or transfers the flash from an edit
    /// to the original. A superseded link can never open a card or flash a row.
    private func finishMessageLanding(_ requested: EventId, model: TimelineModel, readers: ReaderPool, navigation: Int, flash: Bool) {
        guard timeline.model === model, isLatestNavigation(navigation) else {
            return
        }
        switch model.focus {
        case .placing, .waitingForOwner, .unavailable, .storeFailed:
            _ = withObservationTracking {
                model.focus
            } onChange: { [weak self, weak model] in
                MainActor.assumeIsolated {
                    self?.tasks.onNextTurn { [weak self, weak model] in
                        guard let model else { return }
                        self?.finishMessageLanding(requested, model: model, readers: readers, navigation: navigation, flash: flash)
                    }
                }
            }
        case .placed(let event):
            tasks.spawn { [weak self, weak model] in
                guard let model else { return }
                let placement = await Self.placement(of: event, in: model.room, readers: readers)
                guard let self, self.timeline.model === model, self.isLatestNavigation(navigation) else { return }
                if case .thread(let root, let target) = placement {
                    self.openThread(root, in: model.key, jump: ThreadCardJump(event: target, landing: flash ? .flash : .select, focusConversation: true),
                                    navigation: navigation)
                } else if flash, event != requested, self.timeline.searchJump?.event == requested {
                    self.timeline.flashSearchResult(event, marks: [])
                }
            }
        case .none, .notFound, .forbidden:
            return
        }
    }

    /// Resolves a stored edit and locates the result within the room named in its link.
    nonisolated static func placement(of event: EventId, in room: RoomId, readers: ReaderPool) async -> EventPlacement {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> EventPlacement in
                guard case .interned(let roomNid) = try snapshot.lookup(room),
                      case .interned(let reference) = try snapshot.lookup(event) else { return .notStored }
                guard reference.container == roomNid else { return .wrongRoom }
                let target = try ContextLoader.original(of: event, in: room, snapshot) ?? event
                switch try RelationsRead.threadAssignment(of: target, in: snapshot) {
                case .thread(let root): return .thread(root: root, target: target)
                case .main: return .main(target)
                case .notComputed, .unresolved: return .notStored
                }
            }.value
        } catch {
            Log.ui.error("an event's thread could not be read: \(cases: error)")
            return .notStored
        }
    }

    /// Opens the thread of `root` in the thread card beside the conversation, replacing the thread shown, with focus in
    /// its composer; below 1100 pt of window width the split collapses the list pane (3.3.3).
    /// A thread of a room the window does not show (a Threads list left open after choosing another conversation) first
    /// shows that room, so the card never sits beside another room's conversation.
    package func openThread(_ root: EventId, in timeline: TimelineKey) {
        openThread(root, in: timeline, jump: nil)
    }

    /// Go Back restores the saved offset in the window around `anchor` before showing the thread card.
    func openThread(
        _ root: EventId, in timeline: TimelineKey, restoring place: ThreadVisit, anchor: TimelineAnchor, navigation: Int,
        prepared: PreparedTimelineOpening?, mentionHandles: [UserId: Bool]
    ) {
        openThread(root, in: timeline, jump: nil, place: place, anchor: anchor, navigation: navigation,
                   openings: (nil, prepared), mentionHandles: mentionHandles)
    }

    /// Bind typing to the reply, even while the parent room is still opening.
    func beginReply(to key: TimelineKey, navigation: Int, typing: [OpeningSelection.Typing]) {
        guard let shell = window as? ShellWindow, !shell.isComposing, !shell.isUnderSheet else { return }
        shell.makeFirstResponder(nil)
        shell.returningComposer = ReturningComposer(
            navigation: navigation, draft: key, edit: threadCard.timeline.returningEdit(for: key), typingAfterReturn: typing)
    }

    /// A cross-room page jump needs both transcripts. Get their local openings in
    /// parallel and hand over any inline draft only when this click is still current.
    func openPageThread(_ root: EventId, at event: EventId?, in conversation: TimelineKey, from page: NSViewController) {
        guard let session, session.surface.key == conversation.account else { return }
        let room = conversation.room
        let jump = event.map { ThreadCardJump(event: $0, landing: .select) }
        let moving = session.shownRoom != room
        let sidebar = page === session.list
        let list = keyboardList
        let ticket = startNavigation(keepingRoomBrowser: moving && !sidebar)
        if (moving && sidebar) || list != nil {
            let draft = TimelineKey(account: conversation.account, room: room, thread: .thread(root: root))
            beginReply(to: draft, navigation: ticket, typing: list?.typingAfterReturn ?? [])
        }
        guard moving else {
            openThread(root, in: conversation, jump: jump, navigation: ticket)
            return
        }
        let tab = draftsPage?.tab
        tasks.spawn { [weak self, weak session, weak page] in
            guard let session else { return }
            let openings = await Self.threadOpenings(in: session, room: room, root: root)
            guard let self, let page, isLatestNavigation(ticket), self.session === session, lockedSlots.state == .active,
                  isSignedIn(conversation.account), sidebar || threadsPage === page || (draftsPage === page && draftsPage?.tab == tab) else { return }
            closeRoomBrowser()
            openThread(root, in: conversation, jump: jump, navigation: ticket, openings: openings)
        }
    }

    nonisolated static func threadOpenings(
        in session: AccountSession, room: RoomId, root: EventId, parent: TimelineAnchor = .liveEnd, replies: TimelineAnchor = .liveEnd,
        needsParent: Bool = true
    ) async -> (parent: PreparedTimelineOpening?, replies: PreparedTimelineOpening?) {
        await withTrackedTaskGroup(in: Activity.current, of: PreparedTimelineOpening?.self) { group in
            group.addTask("window.openPageReplies") {
                await session.prepareOpening(of: room, at: replies, thread: .thread(root: root), speculative: true)
            }
            let conversation = needsParent ? await session.prepareOpening(of: room, at: parent, speculative: true) : nil
            return (conversation, await group.next() ?? nil)
        }
    }

    /// Opens stored threads immediately and gives an unresolved root its own right-card state.
    func openThread(
        _ root: EventId, in timeline: TimelineKey, jump: ThreadCardJump?, place: ThreadVisit? = nil, anchor: TimelineAnchor = .liveEnd,
        navigation: Int? = nil, rootAnchor: ThreadRootAnchor = .top,
        openings: (parent: PreparedTimelineOpening?, replies: PreparedTimelineOpening?) = (nil, nil),
        mentionHandles: [UserId: Bool] = [:]
    ) {
        guard let session, session.surface.key == timeline.account, lockedSlots.state == .active else {
            return
        }
        // A Threads card typing in this thread hands its draft over first, so the panel's composer opens with it.
        threadsTab?.letGoOfReply(for: root)
        if session.shownRoom != timeline.room {
            session.show(timeline.room, anchor: .liveEnd, thread: .main, interactive: openings.parent != nil, prepared: openings.parent)
            parts.recording.record(.navigated(.room(timeline.account, timeline.room)))
        } else if roomBrowser == nil, history.current?.page != nil {
            // Leaving Threads for a panel in the room underneath skips session.show.
            // Record the visit here so one Back returns to the card in Threads.
            visit(HistoryEntry(account: timeline.account, room: timeline.room))
            refreshNavigation()
        }
        cancelThreadOpening()
        if place == nil, let current = threadCard.content, current.room == timeline.room, current.root == root, split.isRightCardShown {
            if jump?.focusComposer != false {
                rememberRoomWriter()
                threadCard.focusComposer()
            }
            if let navigation { resumeHistoryTyping(navigation, in: threadCard.composer) }
            applyThreadJump(jump, root: root)
            return
        }
        let key = TimelineKey(account: timeline.account, room: timeline.room, thread: .thread(root: root))
        let openingAnchor = if let jump, jump.landing != .select, jump.event != root, place == nil { TimelineAnchor.around(jump.event) } else { anchor }
        let cached = preparedThreadOpenings.takeOpening(for: key, at: openingAnchor)
        let thread = session.makeThread(
            root: root, in: timeline.room, anchor: openingAnchor, compactOpening: place == nil && openingAnchor == .liveEnd,
            prepared: openings.replies ?? cached, mentionHandles: mentionHandles)
        // The timeline and reply box appear together after a local read. A fast first word (or
        // Return) already belongs to this thread while the channel editor still has focus.
        var ticket = navigation
        if place == nil, jump == nil, let shell = window as? ShellWindow, !shell.isComposing, !shell.isUnderSheet,
           let draft = thread.composer.draftKey {
            if navigation == nil { supersedePendingNavigation() }
            let owner = navigation ?? navigationTicket
            ticket = owner
            if shell.returningComposer?.navigation != owner {
                shell.returningComposer = ReturningComposer(
                    navigation: owner, draft: draft, reply: thread.composer.textView, edit: threadCard.timeline.returningEdit(for: draft))
            }
        }
        let opening = ThreadCardOpening(
            root: root, conversation: timeline, model: thread.model, composer: thread.composer, jump: jump, place: place, navigation: ticket)
        opening.rootAnchor = rootAnchor
        threadCardOpening = opening
        let heldRoot = self.timeline.model?.room == timeline.room ? TimelineItem.row(.item(.event(root)), in: self.timeline.displayed) : nil
        let expectsReplies: Bool = if let heldRoot, case .root(let count, _)? = TimelineRowHeader.header(of: heldRoot.content)?.thread {
            count != .exact(0)
        } else {
            false
        }
        if place != nil, case .read(let rootItem?) = thread.model.threadRoot {
            showThread(opening, rootItem: rootItem, session: session)
        } else if let heldRoot, place == nil, !expectsReplies {
            showThread(opening, rootItem: heldRoot, session: session)
        } else {
            thread.model.contentApplied = { [weak self, weak model = thread.model] in
                if let model {
                    self?.waitForThreadRoot(model)
                }
            }
            waitForThreadRoot(thread.model)
        }
    }

    /// Once the local read has no root, the requested thread's right card takes over while the event is fetched.
    private func showPendingThreadRoot(_ opening: ThreadCardOpening, in session: AccountSession) {
        if let ticket = opening.replyNavigation { resumeHistoryTyping(ticket, in: nil) }
        let focusWasInCard = focusedRegion == .rightCard
        saveThreadDraft()
        yieldProfilePanel()
        threadCard.showRootPending()
        inspector.show(.thread(opening.conversation.room, root: opening.root), controller: threadCard)
        sideCard.slots.fill(.header, with: threadCard.headerSlot)
        timeline.openThreadRoot = nil
        if !split.isRightCardShown {
            timeline.changingPane { split.showRightCard(true) }
        }
        if focusWasInCard {
            window?.makeFirstResponder(threadCard.header.close)
        }
        fetchThreadRoot(opening, in: session)
    }

    /// Runs the root read and shows its placeholder only when the same attempt is still unresolved after 150 ms.
    private func fetchThreadRoot(_ opening: ThreadCardOpening, in session: AccountSession) {
        opening.attempt += 1
        opening.readAfterFetch = nil
        let attempt = opening.attempt
        let clock = OpenedClock.continuous(of: parts.time)
        tasks.spawn { [weak self, weak opening] in
            guard (try? await clock.sleep(for: .seconds(MotionToken.loadingDelay.seconds))) != nil,
                let self, let opening, self.isCurrent(opening), opening.attempt == attempt, !opening.didFail
            else { return }
            self.threadCard.showRootLoading()
        }
        let events = session.surface.events
        let root = opening.root
        let room = opening.conversation.room
        tasks.spawn { [weak self, weak opening] in
            let result = attempt == 1 ? await events.fetch(root, in: room) : await events.retry(root, in: room)
            guard let self, let opening, self.isCurrent(opening), opening.attempt == attempt, !opening.preparingPlace else { return }
            self.receiveThreadRoot(result, for: opening)
        }
    }

    /// Rejects responses after a new request, account switch, card close, or later navigation.
    private func isCurrent(_ opening: ThreadCardOpening) -> Bool {
        threadCardOpening === opening && lockedSlots.state == .active && session?.surface.key == opening.conversation.account
            && session?.shownRoom == opening.conversation.room && opening.navigation.map(isLatestNavigation) != false
    }

    /// Gives each fetch outcome one meaning. A stored event still has to be turned into a root by the live query.
    private func receiveThreadRoot(_ result: EventLoad, for opening: ThreadCardOpening) {
        if case .read(let item?) = opening.model.threadRoot, let session, opening.place == nil {
            showThread(opening, rootItem: item, session: session)
            return
        }
        switch result {
        case .stored:
            opening.readAfterFetch = opening.model.windowReads
            opening.model.refresh()
        case .notFound:
            showThreadRootFailure(opening, sentence: AppCopy.threadRootNotFound, canRetry: false)
        case .forbidden:
            showThreadRootFailure(opening, sentence: AppCopy.threadRootForbidden, canRetry: false)
        case .unavailable(let failure):
            let retry = switch failure {
            case .connectivity, .outcomeUnknown, .rateLimited, .serverTransient, .storageTransient: true
            default: false
            }
            showThreadRootFailure(opening, sentence: AppCopy.threadRootUnavailable, canRetry: retry)
        case .storeFailed(let failure):
            showThreadRootStoreFailure(opening, failure: failure)
        }
    }

    /// A failed Mac read is separate from the server's answer about the message.
    private func showThreadRootStoreFailure(_ opening: ThreadCardOpening, failure: StoreFailure) {
        showThreadRootFailure(
            opening, sentence: AppCopy.threadRootStoreUnavailable, canRetry: failure.failureClass(under: .salvageReadOnly) == .storageTransient)
    }

    /// Leaves the requested thread's header and a single failure line in the right card.
    private func showThreadRootFailure(_ opening: ThreadCardOpening, sentence: String, canRetry: Bool) {
        opening.didFail = true
        opening.readAfterFetch = nil
        let retry: StateAction? = canRetry ? .tryAgain { [weak self, weak opening] in
            guard let self, let opening, let session = self.session, self.isCurrent(opening), opening.didFail else { return }
            opening.didFail = false
            let heldFocus = self.focusedRegion == .rightCard
            self.threadCard.showRootPending()
            if heldFocus {
                self.window?.makeFirstResponder(self.threadCard.header.close)
            }
            self.fetchThreadRoot(opening, in: session)
        } : nil
        threadCard.showRootFailure(sentence: sentence + ".", retry: retry)
    }

    /// Rechecks the pending thread when the store publishes its root. An older request cannot replace a later one.
    private func waitForThreadRoot(_ model: TimelineModel) {
        guard let opening = threadCardOpening, opening.model === model, !opening.preparingPlace, isCurrent(opening), let session
        else {
            return
        }
        let content = model.content
        guard case .read(let item?) = model.threadRoot else {
            if opening.attempt == 0 {
                switch content {
                case .loaded, .failedKeeping, .failed: showPendingThreadRoot(opening, in: session)
                case .loading: break
                }
            } else if let reads = opening.readAfterFetch, model.windowReads > reads {
                switch content {
                case .failed(let failure), .failedKeeping(_, let failure):
                    showThreadRootStoreFailure(opening, failure: failure)
                case .loaded:
                    showThreadRootFailure(opening, sentence: AppCopy.threadRootHidden, canRetry: false)
                case .loading:
                    break
                }
            }
            return
        }
        guard let place = opening.place?.reading else {
            showThread(opening, rootItem: item, session: session)
            return
        }
        opening.preparingPlace = true
        let card = threadCard.timeline
        let width = split.isRightCardShown ? shell.rightCard.card.frame.width : split.rightCardOpeningWidth
        tasks.spawn { [weak self, weak opening, weak session] in
            guard let opening else { return }
            await card.prepareThreadReturn(opening.model, root: item, to: place, cardWidth: width)
            guard let self, let session, self.threadCardOpening === opening, self.session === session, self.lockedSlots.state == .active,
                session.shownRoom == opening.conversation.room, opening.navigation.map(self.isLatestNavigation) != false,
                case .read(let root?) = opening.model.threadRoot
            else {
                return
            }
            self.showThread(opening, rootItem: root, session: session)
        }
    }

    /// Opening another thread from this one keeps the original return point.
    private func rememberRoomWriter() {
        if let field = window?.firstResponder as? ComposerTextView,
           field === pane.composer?.textView || field === pane.inlineEditor?.composer.textView {
            interruptedRoomEditor = field
        }
    }

    /// Swaps the header, rows and composer in one turn, at the root or at the place history saved.
    private func showThread(_ opening: ThreadCardOpening, rootItem: TimelineItem, session: AccountSession) {
        opening.model.contentApplied = {}
        threadCardOpening = nil
        rememberRoomWriter()
        saveThreadDraft()
        yieldProfilePanel()
        let timeline = opening.conversation
        let root = opening.root
        let replies: String =
            if let header = TimelineRowHeader.header(of: rootItem.content), case .root(let count, _) = header.thread {
                RowInteractionsLayout.repliesText(count)
            } else {
                ""
            }
        // The card names the thread's room only once the header shows that room: while another room's header is still
        // up (the room was chosen and its facts are not read yet) its name and kind belong to the other room.
        let shown = header.content.flatMap { $0.conversation == timeline.room.rawValue ? $0 : nil }
            ?? Self.headerWhileReading(
                timeline.room, item: session.list.displayed.first { $0.id == timeline.room }, locale: parts.locale,
                capabilities: session.capabilities.current, call: drawnCallItem, images: [:])
        let roomName: String =
            if let facts = shownFacts, facts.room == timeline.room {
                conversationName(of: timeline.room, facts: facts, in: session)
            } else {
                shown.name
            }
        let content = ThreadCardContent(
            room: timeline.room, root: root, roomName: roomName, kind: Self.threadKind(shown.kind), notEncrypted: threadRoomNotEncrypted(timeline.room),
            repliesWords: replies)
        if let place = opening.place?.reading {
            threadCard.timeline.expectReadingPlace(place)
        }
        threadCard.show(content, root: rootItem, model: opening.model, history: session.surface.pagination, composer: opening.composer)
        inspector.show(.thread(timeline.room, root: root), controller: threadCard)
        sideCard.slots.fill(.header, with: threadCard.headerSlot)
        // Named before the card takes its width, so the conversation, laid out again at once, keeps in place what of
        // this message the person acted on: the replies line they clicked, else the message's top, brought into view
        // first when none of it showed (Motion rule 5). Closing keeps the same.
        self.timeline.openThreadAnchor = opening.rootAnchor
        if opening.place == nil, case .top = opening.rootAnchor {
            self.timeline.bringThreadRootIntoView(root)
        }
        self.timeline.openThreadRoot = root
        if opening.place == nil || !split.isRightCardShown {
            self.timeline.changingPane { split.showRightCard(true) }
        }
        if opening.place != nil {
            sideCard.view.layoutSubtreeIfNeeded()
        }
        threadCard.timeline.drawNow(restoring: opening.place?.reading)
        guard opening.place?.replying != false else { return }
        if opening.jump?.focusComposer != false || opening.navigation.map(startedWriting(in:)) == true {
            // A new query takes precedence over restoring a writer. Escape
            // should still return to the thread, even if it arrived later.
            if focus.hasKeyboard(.searchField), let editor = threadCard.composer?.textView {
                searchField.conversationChanged(resuming: editor)
                search?.returnFocus = .view(WeakView(editor))
            } else {
                threadCard.focusComposer()
                threadCard.timeline.resumeInlineEdit()
            }
        }
        if let ticket = opening.navigation { resumeHistoryTyping(ticket, in: threadCard.composer) }
        applyThreadJump(opening.jump, root: root, animate: false)
    }

    /// Acts on a destination after its own thread is showing.
    private func applyThreadJump(_ jump: ThreadCardJump?, root: EventId, animate: Bool = true) {
        guard let jump else {
            return
        }
        if jump.focusConversation {
            timeline.model?.focus(on: root)
        }
        if jump.landing == .edit {
            threadCard.timeline.editOriginal(jump.event)
        } else if jump.event != root {
            threadCard.timeline.showOriginal(jump.event, flash: jump.landing == .flash, animate: animate, marks: jump.marks)
        } else if jump.landing == .flash {
            threadCard.timeline.flashSearchResult(jump.event, marks: jump.marks)
        }
    }

    /// The composer of the thread of `root` for a Threads card's reply box (DESIGN.md C54), the one `makeThread` makes
    /// with the thread's draft; nil when the thread card shows that thread, whose composer takes the focus instead, so a
    /// thread never has two composers on one draft.
    func threadsTabReplyComposer(_ root: EventId, in room: RoomId, handles: [UserId: Bool]) -> (model: TimelineModel, composer: ComposerController)? {
        if case .thread(let shownRoom, let shown) = inspector.content, shownRoom == room, shown == root, split.isRightCardShown {
            threadCard.focusComposer()
            return nil
        }
        guard let session, session.shownRoom == room else {
            return nil
        }
        return session.makeThread(root: root, in: room, mentionHandles: handles)
    }

    /// A reply went out from a Threads card: the thread is read up to `event`, the newest reply the card showed, as
    /// replying is an explicit act (`RoomActions.markThreadRead`).
    func markThreadReadAfterCardReply(_ root: EventId, at event: EventId, in room: RoomId) {
        guard let session else {
            return
        }
        let actions = session.actions
        session.ui.spawn { _ in
            do {
                try await actions.markThreadRead(room, root: root, at: event)
            } catch {
                Log.ui.error("the thread was not marked read after a reply from its card: \(cases: error)")
            }
        }
    }

    /// The kind the thread card's reply box gives a room the conversation header shows as `kind`: a number sign for a
    /// public room, the padlock for a private one, no glyph for a one-to-one conversation (Slack never puts a padlock
    /// on a DM) or while the room's kind is not known yet.
    package static func threadKind(_ kind: HeaderKind?) -> ThreadRoomKind {
        switch kind {
        case .publicRoom?: .channel
        case .privateRoom?: .privateRoom
        case .person?: .directMessage
        case nil: .unknown
        }
    }

    /// Whether `room` lacks encryption as the conversation header shows it, once the header shows that room; until its
    /// facts are read the box says nothing, and `refreshShell` tells the card when they arrive.
    func threadRoomNotEncrypted(_ room: RoomId) -> Bool {
        guard let shown = header.content, shown.conversation == room.rawValue else {
            return false
        }
        return shown.notEncrypted
    }

    /// Abandon input for a reply box that will no longer be presented.
    func cancelThreadOpening() {
        if let ticket = threadCardOpening?.replyNavigation { resumeHistoryTyping(ticket, in: nil) }
        threadCardOpening = nil
    }

    /// Closes the thread card, its composer's draft saved at once (as `releaseThreadForOtherContent()` saves it), so the
    /// thread opened again shows what was typed in its last 2 s. When F6 gave the card focus, focus returns to the owner
    /// it came from. A reply that interrupted an edit returns to that editor, with its selection intact.
    package func closeThread(returningToActivity: Bool = true) {
        cancelThreadOpening()
        guard case .thread = inspector.content else {
            return
        }
        let editor: ComposerTextView? = switch focusedRegion {
        case .composer: pane.composer?.textView
        case .conversation: window?.firstResponder as? ComposerTextView
        // Escape from the reply editor moves to reading. Closing from
        // there returns to the room's messages, just as F6 can.
        case .rightCard: window?.firstResponder === threadCard.timeline.table ? nil : interruptedRoomEditor
        default: nil
        }
        interruptedRoomEditor = nil
        saveThreadDraft()
        timeline.changingPane { split.showRightCard(false) }
        sideCard.slots.clear(.header)
        inspector.clear()
        threadCard.clear()
        timeline.openThreadRoot = nil
        if returningToActivity, returnFromActivityDetail() { return }
        // A new query or choice already has the keyboard. Passing it through
        // the room here would reopen suggestions over the submitted results.
        if let search, search.isOpen, searchField.focused || window?.firstResponder === search.page.document {
            focus.unregister(.rightCard)
            return
        }
        if let editor, canResumeWriting(in: editor) {
            releaseRightCardFocus(otherwise: editor)
        } else {
            releaseRightCardFocus(otherwise: timeline.table)
        }
    }

    /// Lets go of the thread before the right card shows something else: its header leaves the slot and its timeline and
    /// composer their thread, the composer's draft saved at once, so the thread opened again shows what was typed.
    func releaseThreadForOtherContent() {
        cancelThreadOpening()
        interruptedRoomEditor = nil
        guard case .thread = inspector.content else {
            return
        }
        saveThreadDraft()
        sideCard.slots.clear(.header)
        threadCard.clear()
        timeline.openThreadRoot = nil
    }

    /// Saves the thread composer's draft now, its save still waiting out the 2 s dropped, before the card lets go of
    /// the composer; nothing for an account that left, whose drafts go with it.
    private func saveThreadDraft() {
        guard let composer = threadCard.composer, let key = composer.draftKey, scopes.admits(key.account) else {
            return
        }
        // A card can resume this exact draft in the same turn. Hand it over
        // before closing the panel. The keeper writes it to disk asynchronously.
        composer.keepDraftNow()
    }

    /// Empties the right card's body. A thread shown there closes as its close button closes it: the card hides, its
    /// header leaves the slot and its timeline and composer let go of the thread, so no dead header stays over an
    /// empty body and no other account's thread stays alive.
    func clearInspector(returningToActivity: Bool = true) {
        closeThread(returningToActivity: returningToActivity)
        inspector.clear()
    }

    /// Names the open thread's room in the card (its header's VoiceOver value and its reply box) from the conversation
    /// header's `content` of `room`, once the room's facts are read: a card opened before them (a notification switching
    /// rooms) is named then.
    func retitleThreadCard(from content: ConversationHeaderContent, of room: RoomId) {
        guard case .thread(let threadRoom, _) = inspector.content, threadRoom == room else {
            return
        }
        threadCard.retitle(roomName: content.name, kind: Self.threadKind(content.kind))
    }

    /// Closes the thread card when the conversation shown is not the thread's room any more.
    func closeThreadOutsideShownRoom() {
        if let opening = threadCardOpening, opening.conversation.room != session?.shownRoom {
            cancelThreadOpening()
        }
        guard case .thread(let room, _) = inspector.content, session?.shownRoom != room else {
            return
        }
        let opening = threadCardOpening
        closeThread()
        threadCardOpening = opening
    }

    /// ⋯ in the thread card's header: the root's message menu from the button, as Slack's menu card (C65).
    /// The thread card's timeline keeps the card, so it closes when the card shows another thread or closes, and its
    /// items act only while the thread they were opened for shows.
    private func showThreadRootMenu(from anchor: NSView) {
        guard let root = threadCard.content?.root, case .thread(let room, _) = inspector.content, let session else { return }
        let readers = session.surface.readers
        let user = session.surface.account.userId
        session.ui.spawn { [weak self, weak session, weak anchor] ui in
            let follows = try? await readers.read { snapshot throws(StoreFailure) in
                try ActivityPreferences.follows(root, in: room, by: user, snapshot: snapshot)
            }.value
            guard let self, let session, let anchor, self.session === session, self.threadCard.content?.root == root,
                self.inspector.content == .thread(room, root: root)
            else { return }
            self.threadCard.timeline.openMessageMenuCard(of: .item(.event(root)), from: anchor) { menu in
                if let follows {
                    menu.addItem(.separator())
                    menu.addItem(session.activityThreadItem(root: root, room: room, follows: follows) { [weak self] in
                        ui.inform(L10n.activityInboxSaveFailed(), on: self?.window)
                    })
                }
            }
        }
    }

    /// The item that turns the account's notifications for the replies of `root` in `timeline`'s room off or on, read as
    /// the thread card's ⋯ reads it; nil for another account's timeline or when the choice cannot be read.
    func repliesNotificationItem(root: EventId, in timeline: TimelineKey) async -> NSMenuItem? {
        guard let session, session.surface.key == timeline.account else {
            return nil
        }
        let readers = session.surface.readers
        let user = session.surface.account.userId
        let room = timeline.room
        guard
            let follows = try? await readers.read({ snapshot throws(StoreFailure) in
                try ActivityPreferences.follows(root, in: room, by: user, snapshot: snapshot)
            }).value, self.session === session
        else {
            return nil
        }
        let ui = session.ui
        let item = session.activityThreadItem(root: root, room: room, follows: follows) { [weak self] in
            ui.inform(L10n.activityInboxSaveFailed(), on: self?.window)
        }
        // Slack's message menu draws its bell, struck through while the replies notify.
        let glyph: IconOutline = follows ? .levelOff : .prefsNotifications
        item.image = MenuCard.glyphImage(glyph.image(side: MessageMenu.glyphSide))
        return item
    }

    /// The message menu of the open thread's root, built from the root's item whether or not its row is scrolled into
    /// the card; nil while no thread is open.
    package func threadRootMenu() -> NSMenu? {
        guard let root = threadCard.content?.root, case .thread = inspector.content else {
            return nil
        }
        return threadCard.timeline.messageMenu(of: .item(.event(root)))
    }
}

/// Where the store places an event (`RelationsRead.threadAssignment`).
enum EventPlacement {
    /// The main timeline.
    case main(EventId)
    /// The thread of this root.
    case thread(root: EventId, target: EventId)
    /// The store does not hold the event yet.
    case notStored
    /// Its stored identity belongs to a different room.
    case wrongRoom
}

/// A thread that has been requested while its root is being read.
final class ThreadCardOpening {
    let root: EventId
    /// The conversation the card belongs beside.
    let conversation: TimelineKey
    /// The live thread query.
    let model: TimelineModel
    /// The new thread's reply box.
    let composer: ComposerController
    /// An optional destination within the new thread.
    let jump: ThreadCardJump?
    /// The saved row and offset for a history return.
    let place: ThreadVisit?
    /// The history navigation that opened this thread, if any.
    let navigation: Int?
    /// A background thread must not consume or cancel the room's pending input.
    var replyNavigation: Int? { place?.replying == false ? nil : navigation }
    /// Whether the saved viewport's layout has started.
    var preparingPlace = false
    /// Identifies the current request, including an explicit retry.
    var attempt = 0
    /// The number of timeline reads before the fetched root was ready for a refreshed read.
    var readAfterFetch: UInt64?
    /// Whether this attempt has ended in a visible failure.
    var didFail = false
    /// What of the root's row the conversation keeps in place as the card opens and closes.
    var rootAnchor = ThreadRootAnchor.top

    /// A thread to show once its destination is ready.
    init(
        root: EventId, conversation: TimelineKey, model: TimelineModel, composer: ComposerController, jump: ThreadCardJump?, place: ThreadVisit?,
        navigation: Int?
    ) {
        self.root = root
        self.conversation = conversation
        self.model = model
        self.composer = composer
        self.jump = jump
        self.place = place
        self.navigation = navigation
    }
}

/// What to do once the destination message is present in its own transcript.
enum MessageLanding {
    /// Select the destination message for keyboard actions.
    case select
    /// Draw temporary attention to the destination after a jump.
    case flash
    /// Open the editor on the destination once its message is present.
    case edit
}

/// The message a thread-opening action wants to show.
struct ThreadCardJump {
    /// The message in the new thread.
    let event: EventId
    /// What to do with the target after opening its thread.
    let landing: MessageLanding
    /// Whether to centre the adjoining transcript at the root after the root is available.
    let focusConversation: Bool
    let focusComposer: Bool
    let marks: [String]

    /// A destination in a thread, optionally linked from the adjoining transcript.
    init(event: EventId, landing: MessageLanding, focusConversation: Bool = false, focusComposer: Bool = true, marks: [String] = []) {
        self.event = event
        self.landing = landing
        self.focusConversation = focusConversation
        self.focusComposer = focusComposer && landing != .edit
        self.marks = marks
    }
}

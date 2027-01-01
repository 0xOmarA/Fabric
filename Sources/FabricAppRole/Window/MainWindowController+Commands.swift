package import AppKit
internal import FabricComponents
internal import FabricAPI
internal import FabricAccount
package import FabricCore
package import FabricPresentation
internal import FabricRuntime
internal import FabricSync
internal import FabricTextLayout
package import FabricUI
internal import FabricStore
internal import FabricStrings
internal import Foundation
internal import os

/// Fabric's menu commands of the main window (ES 1.8.8): each one is enabled exactly when it can act on what the window
/// shows, and carries out its effect through the shown account's surface: navigation reads the store, room commands are
/// recorded in the account's inbox, forms and the inspector are views over FabricUI's models.
///
/// | Command | Enabled when | Effect |
/// |---------|--------------|--------|
/// | New Message, New Group or Room, Browse Public Rooms, Search, Show Details | an account is shown and not locked (and, for Details, the conversation shown has details or they are open) | the person prompt and `sync.openDM`; the create-room and directory forms; the search pane; the switcher; the inspector shown or hidden |
/// | Threads | the visible conversation or full Activity feed offers it and the account is unlocked | the Threads tab on the current surface |
/// | Members, Room Info, Mark as Read, Leave, Jump to First Unread | a room is shown and the account is not locked (for Room Info, the conversation has details) | the inspector's member list or room settings; `sync.markRoomRead`; `sync.membership` leave after confirming; the timeline at the first unread event |
/// | Reply, Reply in Thread, React | the selected row of the card with focus offers it, or its last message while no row is selected (DESIGN.md 3.29.4; the thread card's rows offer no Reply in Thread) and the account is not locked (the rows are under the locked page, DESIGN.md 3.20.6) | that card's composer's reply; a reaction chosen from the picker, the account's recent reactions first |
/// | Back, Forward | the history has a room that way and the account is not locked | the room shown before or after |
/// | Previous/Next Room, Previous/Next Unread | the list has such a room that way and the account is not locked | that room, focus kept in the list |
/// | Space 1 to 9 | the rail has that many spaces and the account is not locked | the list filtered to the space |
/// | Pin, Low Priority, Alerts, Start Voice Call, Start Video Call | the conversation menu's rules and the account is not locked | the tag or rule changed; a call placed |
///
/// While the account is locked the list and the conversation are hidden under the locked views (DESIGN.md 3.20.6), so
/// no command acts on them: nothing is queued while locked, and no conversation the user cannot see is left, marked or
/// called.
/// | Bigger, Smaller, Actual Size | the size can move that way | the timeline restyled at the new size, kept in the window's preferences |
/// | Show Sidebar | the sign-in page does not cover the window (it hides the list with the shell) | the list pane shown or collapsed |
/// | Help | always | the Help window |
///
/// The menu bar asks the window's router first: while a sheet or alert is up on the window it disables every item but
/// the Fabric, Window and Help menus' and, under the details sheet, Hide Details, which closes it (DESIGN.md 3.29.2's
/// "Under a sheet", `FabricMenuRouter.windowUnderSheet` and `sheetOwnActions`), whatever this table says.
extension MainWindowController: MenuCommandHandling {
    /// Room commands and suggestions should refer only to a conversation the person can see.
    var coversConversation: Bool {
        roomBrowser != nil || showsActivityFeedOnly || (newMessage != nil && (pane.view.isHidden || pane.newConversationComposer != nil))
    }

    /// Whether `command` applies now.
    package func canPerform(_ command: MenuCommand) -> Bool {
        if command == .findInConversation, searchField.focused, searchField.driver.canFindAfterJump {
            return lockedSlots.state == .active
        }
        if showsActivityFeedOnly, command == .threads || command == .findInConversation {
            return lockedSlots.state == .active && search?.isOpen != true
        }
        if coversConversation {
            switch command {
            case .findInConversation, .toggleInspector, .roomInfo, .threads, .members, .leaveRoom, .jumpToFirstUnread, .jumpToDate,
                .markAsRead, .setRead, .joinsAndLeaves, .editLastMessage, .copyConversationLink, .verifyPerson, .forgetConversation,
                .reply, .replyInThread, .react, .startVoiceCall, .startVideoCall, .shareMyScreen, .togglePin, .toggleLowPriority, .toggleAlerts:
                return false
            default: break
            }
        }
        return switch command {
        case .settings, .help:
            canShowUtility
        case .exportLogs, .reportProblem, .showMainWindow:
            true
        case .toggleSidebar:
            signInPage == nil
        case .jumpToLatest:
            messageTimeline.model != nil && !messageTimeline.view.isHiddenOrHasHiddenAncestor && lockedSlots.state == .active
        case .newMessage, .newRoom, .createSpace, .joinRoom, .openLink:
            session != nil && lockedSlots.state == .active
        case .search, .searchAllRooms, .home, .directMessages, .mentions, .activityInbox, .allUnreads:
            session != nil && lockedSlots.state == .active
        case .findInConversation:
            lockedSlots.state == .active && (findsInActivity || (session?.shownRoom != nil && conversationHasMessages))
        case .toggleInspector:
            offersDetails && lockedSlots.state == .active
        case .roomInfo:
            showsConversationWithDetails && lockedSlots.state == .active
        case .threads:
            offersConversationTabs
        case .members:
            session?.shownRoom != nil && lockedSlots.state == .active
        case .leaveRoom, .jumpToFirstUnread:
            session?.shownRoom != nil && lockedSlots.state == .active
        case .jumpToDate:
            canJumpToDate
        case .setRead(let account, let room, _):
            session?.surface.key == account && session?.shownRoom == room && canPerformMenuItem(.markAsRead)
        case .markAsRead, .unread, .joinsAndLeaves, .editLastMessage, .copyConversationLink, .goToFavourite, .firstAfterFavourites, .verifyPerson,
            .forgetConversation:
            canPerformMenuItem(command)
        case .bigger:
            MediaViewer.showing(in: window).map(\.canZoomIn) ?? (TextSizeSteps.step(from: textLayout.style.textSize, .bigger) != .atLimit)
        case .smaller:
            MediaViewer.showing(in: window).map(\.canZoomOut) ?? (TextSizeSteps.step(from: textLayout.style.textSize, .smaller) != .atLimit)
        case .actualSize:
            MediaViewer.showing(in: window).map(\.canShowActualSize) ?? (textLayout.style.textSize != .standard)
        case .back:
            lockedSlots.state == .active && (searchField.driver.jumpsToConversations || newMessage != nil || activitySourceShown || roomBrowser != nil || searchCanStep(.back) || (!searchHoldsHistory && history.canStep(.back)))
        case .forward:
            lockedSlots.state == .active && (searchCanStep(.forward) || (!searchHoldsHistory && history.canStep(.forward)))
        case .previousRoom:
            lockedSlots.state == .active && canTraverse(.previous, rooms: .any)
        case .nextRoom:
            lockedSlots.state == .active && canTraverse(.next, rooms: .any)
        case .previousUnread:
            lockedSlots.state == .active && canTraverse(.previous, rooms: .unread)
        case .nextUnread:
            lockedSlots.state == .active && canTraverse(.next, rooms: .unread)
        case .space(let slot):
            usesAccountWorkspaces ? signedInAccounts.count >= slot.rawValue : lockedSlots.state == .active && workspaceShortcutNames.count >= slot.rawValue
        case .reply:
            lockedSlots.state == .active && selectedRowOffers(.reply)
        case .replyInThread:
            lockedSlots.state == .active && selectedRowOffers(.replyInThread)
        case .react:
            lockedSlots.state == .active && selectedRowOffers(.react)
        case .startVoiceCall, .startVideoCall, .shareMyScreen:
            lockedSlots.state == .active && canPerformCall(command)
        case .showCallWindow, .answerCall, .declineCall:
            canPerformCall(command)
        case .togglePin, .toggleLowPriority, .toggleAlerts:
            lockedSlots.state == .active && menuRules.isEnabled(command)
        }
    }

    /// Gives a shell destination the main window before opening its focus layer.
    package func perform(_ command: MenuCommand) {
        guard canPerform(command) else {
            return
        }
        if !command.keepsMediaViewerOpen {
            closeViewer()
        }
        switch command {
        case .settings: openSettings(settingsModel.pane)
        case .exportLogs: presentExportLogs()
        case .reportProblem: presentExportLogs(purpose: .report)
        case .showMainWindow: bringForward()
        case .toggleSidebar: split.toggleListPane()
        case .jumpToLatest: messageTimeline.jumpToLatestRows(nil)
        case .newMessage: askForNewMessage()
        case .newRoom: presentCreateRoom(isSpace: false)
        case .createSpace: presentCreateRoom(isSpace: true)
        case .joinRoom: presentDirectory(tab: .rooms)
        case .openLink: askForLinkToOpen()
        case .searchAllRooms: showSearch()
        case .search:
            searchField.driver.endJump()
            focus.focus(.searchField)
            searchField.noteFocus()
            searchField.driver.removeConversationScope()
        case .findInConversation:
            if searchField.focused, searchField.driver.canFindAfterJump { searchField.driver.findAfterJump() }
            else if findsInActivity { activityInbox?.searchFeed() }
            else { findInConversation() }
        case .home:
            if !browseCompactList(.tab(.home)) { chooseConversationList(.home, wholeAccount: true) }
        case .directMessages:
            if !browseCompactList(.tab(.directMessages)) { chooseConversationList(.directMessages) }
        case .mentions: showMentionsView()
        case .activityInbox: showActivityView()
        case .allUnreads: toggleUnreadsView()
        case .toggleInspector: toggleDetails()
        case .togglePin: togglePin()
        case .toggleLowPriority: toggleLowPriority()
        case .toggleAlerts: toggleAlerts()
        case .threads:
            if showsActivityFeedOnly { activityInbox?.chooseThreads() }
            else { chooseTab(.threads) }
        case .members: showMembers()
        case .roomInfo: openConversationDetails()
        case .setRead(let account, let room, let read):
            if let session, session.surface.key == account, session.shownRoom == room {
                setRead(room, to: read, in: session)
            }
        case .markAsRead, .unread, .joinsAndLeaves, .editLastMessage, .copyConversationLink, .goToFavourite, .firstAfterFavourites, .verifyPerson,
            .forgetConversation:
            performMenuItem(command)
        case .leaveRoom: leaveShownRoom()
        case .jumpToFirstUnread: jumpToFirstUnread()
        case .jumpToDate: jumpToDate()
        case .bigger:
            if let viewer = MediaViewer.showing(in: window) {
                viewer.perform(.zoomIn)
            } else {
                stepTextSize(.bigger)
            }
        case .smaller:
            if let viewer = MediaViewer.showing(in: window) {
                viewer.perform(.zoomOut)
            } else {
                stepTextSize(.smaller)
            }
        case .actualSize:
            if let viewer = MediaViewer.showing(in: window) {
                viewer.perform(.actualSize)
            } else {
                applyTextSize(.standard)
            }
        case .back where searchField.driver.jumpsToConversations:
            // Cancel the topmost visit, even if Return is still waiting for
            // its first local match. Leave the conversation history untouched.
            if !searchField.field.editor.hasMarkedText() { _ = searchField.driver.escape() }
            refreshNavigation()
        case .back where newMessage != nil && !searchHoldsHistory: closeNewMessage(restoring: true, keepFirstDraft: true)
        case .back where leaveRoomBrowserPage(): break
        case .back where stepSearch(.back): break
        case .back where !history.canStep(.back) && returnFromActivityDetail(): break
        case .back: step(.back)
        case .forward where stepSearch(.forward): break
        case .forward: step(.forward)
        case .previousRoom: traverse(.previous, rooms: .any)
        case .nextRoom: traverse(.next, rooms: .any)
        case .previousUnread: traverse(.previous, rooms: .unread)
        case .nextUnread: traverse(.next, rooms: .unread)
        case .space(let slot): selectWorkspaceSlot(slot)
        case .reply: messageTimeline.replyToMessage(nil)
        case .replyInThread: messageTimeline.replyInThreadToMessage(nil)
        case .react: messageTimeline.reactToMessage(nil)
        case .help: openHelp()
        case .startVoiceCall, .startVideoCall, .shareMyScreen, .showCallWindow, .answerCall, .declineCall: performCall(command)
        }
    }

    /// Whether `command`'s item is checked: Unread while the list's switch is on, Show Joins and Leaves while the shown
    /// conversation's switch is on.
    package func isChecked(_ command: MenuCommand) -> Bool {
        switch command {
        case .unread, .joinsAndLeaves: isMenuItemChecked(command)
        default: false
        }
    }

    // MARK: Navigation

    /// Command-F uses the Activity list when it is frontmost, or has focus beside a source.
    private var findsInActivity: Bool {
        session?.listView.tab == .mentions && (showsActivityFeedOnly || activityInbox?.ownsKeyboardFocus == true)
    }

    /// Activity traversal stays inside the active feed query instead of falling through to unrelated rooms.
    private func canTraverse(_ step: TraversalStep, rooms: TraversalRooms) -> Bool {
        if session?.listView.tab == .mentions {
            return activityInbox?.canStep(step, unreadOnly: rooms == .unread) == true
        }
        return traversal(step, rooms: rooms) != .none
    }

    /// The row one `step` from the shown room's row in the list as drawn.
    private func traversal(_ step: TraversalStep, rooms: TraversalRooms) -> TraversalTarget {
        guard let session else {
            return .none
        }
        let list = session.list
        return RoomTraversal.target(from: session.shownRoom.flatMap(list.rowID(of:)), in: list.rows, step: step, rooms: rooms)
    }

    /// Go › Previous/Next (Unread) Room: selects the row reached and opens its room as the keyboard in the list would,
    /// keeping focus there. The row is selected first, so a room listed in two sections keeps the copy the step reached
    /// (also when it is the room already shown, whose other copy lies one step on).
    private func traverse(_ step: TraversalStep, rooms: TraversalRooms) {
        if session?.listView.tab == .mentions {
            activityInbox?.stepActivity(step, unreadOnly: rooms == .unread)
            return
        }
        guard let session, case .room(let room, let section) = traversal(step, rooms: rooms) else {
            return
        }
        session.list.select(room, in: section)
        session.open(room, origin: .selection, choosing: true)
    }

    /// Go › Back and Forward: the place shown before or after, in its account. The entry left keeps where the person was
    /// reading it; a conversation opens where the person was reading it, the same row at the same offset, and a message
    /// the window had landed on is landed on again, with its flash.
    /// A step between a conversation's tabs (Back after choosing Threads) only selects the tab: the conversation stays as
    /// it was left, its scroll and its draft with it.
    func step(_ direction: HistoryDirection) {
        keepPagePlace()
        saveHistoryPlace()
        let left = history.current
        guard case .moved(let entry) = history.step(direction) else {
            return
        }
        if roomBrowser?.page.isDestination == true {
            closeRoomBrowser(restoringFocus: entry.page == nil)
            // Recreating an editor that's still here can put a set-aside
            // note back in the typing area and discard the writer's undo.
            if entry.target == .conversation, entry.activity == nil, entry.threadPlace == nil,
               let session, session.surface.key == entry.account, lockedSlots.state == .active,
               session.shownRoom == entry.room, let place = entry.place, isSignedIn(entry.account) {
                _ = startNavigation()
                stepping = entry
                restoreActivityLayout(for: entry)
                if session.resumeCoveredConversation(place) {
                    parts.recording.record(.navigated(.room(entry.account, entry.room)))
                    refreshNavigation()
                    return
                }
            }
        }
        if entry.activity == left?.activity, entry.page == nil, left?.page == nil, stepsBetweenTabs(from: left, to: entry) {
            header.select(entry.target.tab)
            refreshNavigation()
            return
        }
        let returningToWriter = entry.activity == nil && (left?.activity != nil || left?.page != nil)
        showHistoryEntry(entry, direction: direction, resumingInput: returningToWriter)
    }

    /// Shows an account's retained history entry without recording a new visit.
    func showHistoryEntry(_ entry: HistoryEntry, direction: HistoryDirection, resumingInput: Bool = false) {
        if entry.activity == .feed || entry.page != nil {
            stepping = nil
            arrivalTab = nil
            restoreActivityLayout(for: entry)
            if let page = entry.page { restoreSidebarPage(page) }
            return
        }
        // The show this step starts lands on the entry it moved to: it visits nothing (`visit(_:leaving:)`).
        stepping = entry
        selectTabOnArrival(of: entry)
        // One landing at a time: Forward to a message lands on it with its flash; anything else that kept a place
        // returns to that place alone, never to the message as well; a newer step replaces one still landing.
        let landOnMessage = direction == .forward && entry.activity == nil
        if case .message(let event) = entry.target, landOnMessage || entry.place == nil {
            restoreActivityLayout(for: entry)
            let ticket = startNavigation()
            tasks.spawn { [weak self] in
                await self?.showStoredEvent(event, in: entry.room, of: entry.account, navigation: ticket)
            }
        } else if let place = entry.place {
            returnTo(place, of: entry, resumingInput: resumingInput)
        } else {
            restoreActivityLayout(for: entry)
            show(entry.room, of: entry.account, anchor: .readPosition, thread: .main, record: .room(entry.account, entry.room), interactive: true)
        }
    }

    /// Returns to where the person was reading `entry`: the conversation opened around the first row of `place` the store
    /// still holds, put back at its offset (a message gone since, deleted or no longer readable, gives way to the nearest
    /// row still there, and nothing is said), new messages that arrived meanwhile below it; the newest message when the
    /// view followed it. The thread card open then opens again at its own place.
    private func returnTo(_ place: ReadingPlace, of entry: HistoryEntry, resumingInput: Bool) {
        let ticket = startNavigation()
        let shell = window as? ShellWindow
        let key = place.timeline
        if let shell, session?.surface.key == entry.account, resumingInput || shell.firstResponder is ComposerTextView, !shell.isComposing {
            let draft = entry.threadPlace?.replyDraft ?? key
            let destination = draft == key ? timeline : threadCard.timeline
            shell.returningComposer = ReturningComposer(
                navigation: ticket, draft: draft, edit: destination.returningEdit(for: draft),
                intent: draft == key && entry.keepsDraftAside ? .answer : .resume)
        }

        // An unchanged room and its live thread can return together before
        // the next shortcut. Older thread positions still need their own read.
        if let session, session.surface.key == entry.account, isSignedIn(entry.account),
            entry.sidebar != .people || session.listView.tab == .directMessages || session.listModel.directMessagesPrepared,
            let anchor: TimelineAnchor = place.pinned ? .liveEnd : place.event.map(TimelineAnchor.around),
            session.readyForJump(to: key, at: anchor),
            entry.threadPlace.map({ $0.reading.pinned && session.readyForJump(to: $0.reading.timeline) }) != false {
            resumeReading(ReadingReturn(entry: entry, place: place, anchor: anchor), navigation: ticket)
            return
        }
        tasks.spawn { [weak self, weak shell] in
            guard let self, let session = await self.session(of: entry.account, navigation: ticket),
                  let page = await prepareReadingReturn(to: entry, in: session, navigation: ticket) else {
                if shell?.returningComposer?.navigation == ticket { shell?.returningComposer = nil }
                return
            }
            self.resumeReading(page, navigation: ticket)
        }
    }

    /// One visit's parent and optional thread, read before either replaces the current view.
    struct ReadingReturn {
        let entry: HistoryEntry
        let place: ReadingPlace
        let anchor: TimelineAnchor
        var parent: PreparedTimelineOpening?
        var replies: PreparedTimelineOpening?
        var threadAnchor: TimelineAnchor = .liveEnd
        var mentionHandles: [UserId: Bool] = [:]
    }

    func prepareReadingReturn(to entry: HistoryEntry, in session: AccountSession, navigation ticket: Int) async -> ReadingReturn? {
        guard entry.account == session.surface.key, let place = entry.place, place.timeline.account == entry.account,
              place.timeline.room == entry.room, session.ui.isLive, isCurrentNavigation(ticket) else { return nil }
        let anchor = await Self.returnAnchor(of: place, in: session)
        guard isCurrentNavigation(ticket) else { return nil }
        var page = ReadingReturn(entry: entry, place: place, anchor: anchor)
        if let thread = entry.threadPlace?.reading, case .thread(let root) = thread.timeline.thread {
            async let handles = session.replyMentionHandles(for: thread.timeline)
            page.threadAnchor = await Self.returnAnchor(of: thread, in: session, skipping: root)
            (page.parent, page.replies) = await Self.threadOpenings(
                in: session, room: entry.room, root: root, parent: anchor, replies: page.threadAnchor)
            guard isCurrentNavigation(ticket) else { return nil }
            if let replies = page.replies {
                await threadCard.timeline.prepareOpening(replies, cardWidth: split.rightCardOpeningWidth)
            }
            page.mentionHandles = await handles
        } else {
            page.parent = await session.prepareHistoryReturn(to: entry.room, at: anchor)
        }
        // DMs can't reuse a stale order. Keep the outgoing conversation at
        // its original width until the new list can move the divider.
        if entry.sidebar == .people, session.listView.tab != .directMessages, isCurrentNavigation(ticket) {
            await session.listModel.prepareFilter(.people)
        }
        return page
    }

    /// Back, Forward and switching accounts restore a visit without adding a new navigation.
    func resumeReading(_ page: ReadingReturn, navigation ticket: Int) {
        let entry = page.entry
        let key = page.place.timeline
        guard isLatestNavigation(ticket), session?.surface.key == entry.account, lockedSlots.state == .active else { return }
        let leavingFeed = activityInbox != nil && entry.activity == nil
        restoreActivityLayout(for: entry)
        if leavingFeed, entry.threadPlace == nil, entry.target.tab == .messages, isSignedIn(entry.account),
            session?.resumeCoveredConversation(page.place) == true {
            parts.recording.record(.navigated(.room(entry.account, entry.room)))
            resumeHistoryTyping(ticket, in: pane.composer)
            return
        }
        // The switcher may already own the keyboard while the return is being read.
        show(entry.room, of: entry.account, anchor: page.anchor, thread: .main, record: .room(entry.account, entry.room),
             navigation: ticket, focusConversation: !focus.hasKeyboard(.searchField),
             interactive: true, prepared: page.parent, resuming: page.place) { [weak self] _ in
            guard let self, self.isLatestNavigation(ticket) else { return }
            if entry.target.tab == .files, entry.threadPlace == nil, let shell = self.window as? ShellWindow,
                let pending = shell.returningComposer, pending.navigation == ticket {
                pending.resumeFileQuery(in: shell, for: key, files: self.filesTab)
                return
            }
            if entry.threadPlace?.replyDraft == nil {
                self.resumeHistoryTyping(ticket, in: self.pane.composer)
            }
            guard let thread = entry.threadPlace, case .thread(let root) = thread.reading.timeline.thread else { return }
            self.openThread(root, in: key, restoring: thread, anchor: page.threadAnchor, navigation: ticket,
                            prepared: page.replies, mentionHandles: page.mentionHandles)
        }
    }

    /// Accept only the editor opened by this particular history step, never a late result from an earlier step.
    func resumeHistoryTyping(_ ticket: Int, in composer: ComposerController?) {
        guard let shell = window as? ShellWindow, let pending = shell.returningComposer, pending.navigation == ticket else { return }
        pending.resume(in: shell, composer: composer)
    }

    /// The anchor a return to `place` opens at: the newest message for a place that followed it, else the first row of
    /// the place whose event the store still holds, else the newest message. A thread's separately drawn root is skipped.
    package static func returnAnchor(of place: ReadingPlace, in session: AccountSession, skipping root: EventId? = nil) async -> TimelineAnchor {
        guard !place.pinned else {
            return .liveEnd
        }
        let readers = session.surface.readers
        for event in place.events where event != root {
            switch await placement(of: event, in: place.timeline.room, readers: readers) {
            case .main, .thread: return .around(event)
            case .notStored, .wrongRoom: continue
            }
        }
        return .liveEnd
    }

    /// Where the person reads the window now: the conversation, and the thread card beside it while one is open.
    func readingPlaces() -> LeftPlaces {
        var thread: ThreadVisit?
        if case .thread = inspector.content, split.isRightCardShown, let reading = threadCard.timeline.readingPlace() {
            let editor = (window as? ShellWindow)?.lastComposer
            let writingInRoom = !pane.showsTabContent && !activitySourceShown && focusedRegion != .rightCard &&
                (focusedRegion == .composer || (editor != nil && editor === pane.composer?.textView))
            thread = ThreadVisit(reading: reading, replying: !writingInRoom)
        }
        let main = timeline.readingPlace()
        let sidebar = session?.readingSidebar
        let offset = sidebar == nil ? nil : main.flatMap { session?.list.readingOffset(of: $0.timeline.room) }
        return LeftPlaces(main: main, thread: thread, sidebar: sidebar, sidebarOffset: offset, files: filesTab?.readingPlace(),
                          keepsDraftAside: pane.composer?.keepsDraftAside == true)
    }

    /// Go › Jump to First Unread: the shown room at its first event after the read position, work of the account's
    /// scope: a read that ends after the account left, or after the window moved to another account, shows nothing.
    private func jumpToFirstUnread() {
        guard let session, let room = session.shownRoom else {
            return
        }
        let actions = session.actions
        session.ui.spawn { [weak self, weak session] _ in
            let first = await actions.firstUnread(in: room)
            guard case .event(let event) = first, let self, let session, session.drawsInWindow, session.shownRoom == room else {
                return
            }
            if !timeline.displayed.contains(where: { $0.shownEvent == event }) {
                session.show(room, anchor: .around(event), thread: .main)
            }
            timeline.focusUnreadMessage(event)
            parts.recording.record(.navigated(.event(session.surface.key, room, event)))
        }
    }

    // MARK: Room commands

    /// Whether the message the Conversation menu's items act on in the card with focus offers `action`: the selected
    /// one, or the last one when none is selected (DESIGN.md 3.29.4). A transcript the window does not draw offers
    /// nothing, so the item is disabled (and its key beeps) rather than acting where nobody sees it.
    private func selectedRowOffers(_ action: TimelineRowAction) -> Bool {
        let timeline = messageTimeline
        guard !timeline.view.isHiddenOrHasHiddenAncestor, let model = timeline.model, let row = timeline.messageItemsRow else {
            return false
        }
        return TimelineRowAction.available(
            for: timeline.displayed[row], capabilities: model.capabilities.current, room: .read(model.roomCapabilities.current),
            forwarding: model.forwardReach, thread: model.key.thread
        ).contains(action)
    }

    /// The timeline the message commands act on: the thread card's while focus is inside the open card, or while the
    /// Threads tab hides the conversation's transcript and the card is open beside it (what the person is looking at);
    /// the conversation's otherwise.
    var messageTimeline: TimelineViewController {
        guard case .thread = inspector.content, split.isRightCardShown else {
            return timeline
        }
        if let focused = window?.firstResponder as? NSView, focused.isDescendant(of: threadCard.view) {
            return threadCard.timeline
        }
        return timeline.view.isHiddenOrHasHiddenAncestor ? threadCard.timeline : timeline
    }

    /// The own message Edit Last Message edits, and where (DESIGN.md 3.29.4, D16): the newest own message that can be
    /// edited in the timeline the message commands act on, in the thread card's box when that is the card's, else in
    /// the conversation's; nil when that timeline is not drawn or holds none, so the item is disabled.
    func lastOwnMessageToEdit() -> (message: EditableMessage, inThread: Bool)? {
        let target = messageTimeline
        guard !target.view.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        let inThread = target === threadCard.timeline
        guard (inThread ? threadCard.composer : pane.composer) != nil, case .message(let message) = target.newestOwnMessage else {
            return nil
        }
        return (message, inThread)
    }

    /// Room › React (and the row's React action): asks for the reaction with Slack's emoji picker, anchored to `anchor`
    /// (the control the request came from) or else to the message's row where a card shows it, its Frequently Used the
    /// window's recent reactions (the account's `m.recent_emoji`, then Slack's defaults, as the hover bar's emoji), then
    /// toggles it (`RoomActions.toggleReaction`): a key the user already gave is taken back, any other is sent as an
    /// annotation, qualified for emoji presentation (`ReactionKey.outgoing`), never twice.
    func react(to event: EventId, in timeline: TimelineKey, anchor: NSView? = nil) {
        guard let session, session.surface.key == timeline.account else {
            Log.ui.notice("React on a message of an account the window does not show; nothing asked")
            return
        }
        let actions = session.actions
        let ui = session.ui
        let owner = [messageTimeline, self.timeline, threadCard.timeline].first { card in
            card.isViewLoaded && card.model?.key == timeline && !card.view.isHiddenOrHasHiddenAncestor
                && (anchor?.isDescendant(of: card.view) ?? true)
        }
        let row = owner?.displayedItem(of: event)?.id
        let message = row.flatMap { owner?.shownRowView(of: $0) }
        let from = anchor ?? message
        // The toolbar can sit above its row. Preserve its horizontal anchor
        // but keep the picker clear of the visible words on either side.
        var source: CGRect?
        if let anchor, let message, let owner, anchor.isDescendant(of: owner.hoverBar) {
            let region = anchor.bounds.union(anchor.convert(message.visibleRect, from: message))
            source = CGRect(x: anchor.bounds.minX, y: region.minY, width: anchor.bounds.width, height: region.height)
        }
        // Let the picker take focus synchronously, even if the reader pool is busy.
        let opening = TrackedStream<ReactionTarget>.makeStream()
        tasks.spawn {
            opening.continuation.yield(await actions.reactionTarget(event))
            opening.continuation.finish()
        }
        let picker = session.ui.chooseReaction(from: recentReactions.list, anchor: from, source: source, on: window) { [weak self] choice in
            guard case .chosen(let chosen) = choice else {
                return
            }
            let key = ReactionKey.outgoing(chosen)
            self?.tasks.spawn {
                var versions = opening.stream.makeAsyncIterator()
                guard let original = await versions.next() else { return }
                let latest = await actions.reactionTarget(event)
                guard ui.isLive, self?.session?.surface.key == timeline.account else { return }
                guard case .current = original, latest == original else {
                    guard let self else { return }
                    if original == .unreadable || latest == .unreadable {
                        ui.inform(L10n.reactionNotRecorded(), on: self.window)
                    } else {
                        let notice: Toast = original == .gone || latest == .gone ? .reactionTargetGone : .reactionTargetChanged
                        if self.pane.body.isDescendant(of: self.shell.view), !self.pane.body.isHiddenOrHasHiddenAncestor {
                            self.showToast(notice, avoiding: event)
                        } else {
                            ui.inform(notice.text, on: self.window)
                        }
                    }
                    return
                }
                let removal = await ChosenReaction.record {
                    try await actions.toggleReaction(on: event, in: timeline.room, key: key)
                } otherwiseTell: { message in
                    ui.inform(message, on: self?.window)
                }
                if case .some(.some(let removal)) = removal {
                    await MainWindowController.sayRefusal(of: removal, removed: .reaction, actions: actions) { ui.inform($0, detail: $1, on: self?.window) }
                }
            }
        }
        if let picker, picker.isShown, let owner, let row {
            picker.whenGone(owner.holdForReaction(on: row))
        }
    }

    /// Room › Leave: asks first; once confirmed the leave is queued on the room's lane, and the room stops being shown once
    /// the server took it.
    private func leaveShownRoom() {
        guard let session, let room = session.shownRoom else {
            return
        }
        confirmLeave(room, of: session)
    }

    /// Leaves `room` of `session`'s account once the user confirmed (Room › Leave and the composer's `/leave` alike): the
    /// leave is queued on the room's lane and followed to the server's answer, and the window keeps showing the room
    /// until then (CR-W14-19). Once the server took it the window stops showing the room and its inspector, if they still
    /// show it; when the server refused it (the server notices room, `server_notices.md`) the room stays shown and listed
    /// and a sheet says why.
    func confirmLeave(_ room: RoomId, of session: AccountSession) {
        let message = knownName(of: room, in: session).map(AppCopy.leaveQuestion(named:)) ?? AppCopy.leaveQuestion
        let question = Confirmation(message: message, detail: AppCopy.leaveDetail, confirmTitle: AppCopy.leaveConfirm, destructive: true, defaultButton: .cancel)
        session.ui.confirm(question, on: window) { [weak self, weak session] answer in
            guard case .confirmed = answer, let session else {
                return
            }
            let actions = session.actions
            session.ui.spawn { [weak self, weak session] ui in
                let end: DepartureEnd
                do {
                    end = try await actions.leave(room)
                } catch {
                    Log.ui.error("a leave could not be recorded: \(cases: error)")
                    ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                    return
                }
                switch end {
                case .left:
                    if let session, session.shownRoom == room {
                        session.showNoRoom()
                    }
                    if self?.session === session, self?.inspector.content.room == room {
                        self?.clearInspector()
                    }
                case .refused(let refusal):
                    ui.inform(AppCopy.departureRefused(refusal, of: .leave), on: self?.window)
                case .stoppedWaiting:
                    break
                }
            }
        }
    }

    /// File › New Message: the New Message pane, its To field taking names and Matrix IDs.
    private func askForNewMessage() {
        guard let session, offered(.startDirectChat, in: session) else {
            return
        }
        showNewMessage(in: session)
    }

    /// Opens the direct chat with `user`, the one path of every place that reaches a person (a search result, a
    /// profile's Message, the person page of a member or a mention, a conversation's details, a `chat` link): the
    /// existing chat with them (`RoomLinks.directChat`) is shown. With none, nothing is created and nobody is invited:
    /// New Message opens with them in "To:" as a draft (`showNewMessage(to:in:)`), and only its first message creates
    /// the chat and invites them (DESIGN 3.17.1: nothing another person can see happens because someone looked at,
    /// searched for or selected something). A store that cannot be read opens nothing and says so. The read is work of
    /// the account's scope: an answer that comes after the account left, or after the window moved on, shows nothing.
    func openDirectMessage(with user: UserId, in session: AccountSession) {
        guard self.session === session, session.drawsInWindow, let shell = window as? ShellWindow else { return }
        let ticket = startNavigation(keepingRoomBrowser: true)
        let shownBefore = session.shownRoom
        let links = session.surface.links
        // A confirmed Message action can still have the search field editor
        // as first responder. No part of a private message belongs in search.
        shell.makeFirstResponder(nil)
        let input = ReturningComposer(navigation: ticket, draft: nil, reply: pane.composer?.textView, intent: .contact(session.surface.key))
        shell.returningComposer = input
        session.ui.spawn { [weak self, weak session, weak shell] _ in
            let lookup = await links.directChat(with: user)
            guard let self, let session, let shell else { return }
            let current = shell.returningComposer === input
            if current { shell.returningComposer = nil }
            guard current, self.session === session, isLatestNavigation(ticket), session.drawsInWindow, session.shownRoom == shownBefore else {
                keepInterruptedContact(input, in: session)
                return
            }
            switch lookup {
            case .existing(let room):
                leaveActivityForConversation(in: session)
                session.openWithLocalPage(room, origin: .keyboard, continuing: input)
            case .unreadable:
                keepInterruptedContact(input, in: session)
                session.ui.inform(RoomAdminCopy.failure(.storage), on: self.window)
            case .none:
                if self.offered(.startDirectChat, in: session) {
                    self.showNewMessage(to: [user], in: session, continuing: input)
                } else {
                    keepInterruptedContact(input, in: session)
                }
            }
        }
    }

    // MARK: Inspector

    /// Shows `controller` as `content` in the right card under the card's title, and the card itself; nothing while the
    /// account is locked, which draws no right card (DESIGN.md 3.20.6), so a read that ends after the lock opens nothing.
    func inspect(_ content: InspectorContent, controller: NSViewController) {
        guard lockedSlots.state == .active else {
            return
        }
        yieldProfilePanel()
        releaseThreadForOtherContent()
        inspector.show(content, controller: controller)
        sideCard.header.show(title: Self.sideCardTitle(of: content))
        split.showRightCard(true)
    }

    /// The account was locked: the right card closes and lets go of the thread, profile or details it showed, since a
    /// locked account draws no conversation content and no right card (DESIGN.md 3.20.6).
    func closeRightCardForLock() {
        closeDetails()
        releaseThreadForOtherContent()
        split.showRightCard(false)
        inspector.clear()
    }

    /// The right card's title for `content`.
    static func sideCardTitle(of content: InspectorContent) -> String {
        switch content {
        case .empty: L10n.sideCardDetails()
        case .members: L10n.sideCardMembers()
        case .search: L10n.sideCardSearch()
        case .profile: L10n.sideCardProfile()
        case .thread: L10n.threadCardTitle()
        case .shortcuts: L10n.shortcutsTitle()
        }
    }

    /// The members command: the shown room's members in the right card, which stays open. The header's facepile opens
    /// the details sheet's Members tab instead (`showDetailsMembers`).
    func showMembers() {
        guard let session, let room = session.shownRoom else {
            return
        }
        let members = MemberListViewController(scheduler: scheduler)
        members.show(
            MemberListModel(
                room: room, own: session.surface.account.userId, reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler, loading: session.surface.memberLoading))
        inspect(.members(room), controller: members)
    }

    /// Whether the shown conversation's messages can be searched: it is joined or held (an invite or a preview has none
    /// stored).
    private var conversationHasMessages: Bool {
        switch conversation {
        case .joined, .held: true
        case .invited, .none: false
        }
    }

    /// Search All Rooms: the toolbar's field takes focus, unscoped, showing its recents (3.6.1).
    private func showSearch() {
        guard session != nil else {
            return
        }
        focus.focus(.searchField)
        searchField.noteFocus()
    }

    // MARK: Forms

    /// File › New Group or Room (and Create Space… when `isSpace`): the stepped sheet on the window, offering what
    /// the server's room versions allow (owner decision 3); a created room closes it and is shown. With a space as the
    /// list's scope the sheet opens in it, its Add to the space switch offered only once the store says the account may
    /// send `m.space.child` there (DESIGN.md 3.17.2), so that read comes first.
    private func presentCreateRoom(isSpace: Bool) {
        guard let session, offered(.createRoom, in: session) else {
            return
        }
        let isGuest = if case .guest = session.capabilities.current.tokenAccess { true } else { false }
        let server = session.surface.account.userId.server.rawValue
        guard let space = session.rail.chosen else {
            openCreateRoom(NewRoomContext(isGuest: isGuest, isSpace: isSpace, server: server), in: session)
            return
        }
        let tile = session.rail.displayed.first { $0.id == space }
        let name = tile.map { RoomListText.title($0.title, locale: parts.locale) } ?? L10n.roomTitleUnnamed()
        tasks.spawn { [weak self, weak session] in
            guard let session else { return }
            let mayAddRooms = await session.surface.forms.mayAddRooms(to: space)
            guard let self, self.session === session else { return }
            let scope = ScopeSpace(id: space, name: name, mayAddRooms: mayAddRooms, photo: tile?.avatar)
            self.openCreateRoom(NewRoomContext(space: scope, isGuest: isGuest, isSpace: isSpace, server: server), in: session)
        }
    }

    /// Shows New Group or Room's sheet opened in `context` for `session`'s account, its People step suggesting the
    /// people the account's people search finds (DC 14.6).
    private func openCreateRoom(_ context: NewRoomContext, in session: AccountSession) {
        let offer = session.creationOffer.withAdvertisedRules(session.capabilities.current.versions)
        let model = CreateRoomModel(creator: session.surface.forms.creator(inviting: session.surface.identity), offer: offer, time: parts.time)
        offerEmailInvitees(in: model, of: session)
        let people = PeopleSuggestionsModel(finder: session.surface.admin.people(for: session.capabilities.current), time: parts.time)
        let photos = SuggestionPhotoSource(images: session.avatars)
        let controller = FormHosting.createRoom(model, context: context, people: people, photos: photos, spacePhotos: session.avatars) {
            [weak self] in self?.closeForm()
        }
        if !context.isSpace {
            model.reviewCreation = { [weak self, weak model, weak session, weak controller] spec, answer in
                guard let self, let model, let session, let controller, session.drawsInWindow,
                      let form = self.form, case .createRoom(let shown) = form.kind, shown === model else {
                    answer(false)
                    return
                }
                self.confirmRoomCreation(spec, context: controller.context, in: form, session: session, answer: answer)
            }
        }
        present(.createRoom(model), titled: context.isSpace ? FormsCopy.createSpaceTitle : FormsCopy.newGroupTitle, in: session.ui, controller: controller)
        follow(model, of: session, isSpace: context.isSpace)
        if offer.spaceMembers == .offered || offer.spaceMembersOrRequests == .offered {
            let forms = session.surface.forms
            let locale = parts.locale
            tasks.spawn { [weak controller] in
                let spaces = await forms.spacesGrantingAccess(locale: locale)
                controller?.updateJoinedSpaces(spaces)
            }
        }
    }

    /// Confirms a validated room and its recipients before the form submits anything.
    private func confirmRoomCreation(
        _ spec: CreateRoomSpec, context: NewRoomContext, in form: PresentedForm, session: AccountSession, answer: @escaping @MainActor (Bool) -> Void
    ) {
        let title = spec.name.isEmpty ? L10n.createRoomConfirmUnnamed() : L10n.createRoomConfirmTitle(name: spec.name)
        let question = Confirmation(message: title, detail: context.review(spec), confirmTitle: FormsCopy.create, defaultButton: .cancel)
        let prompt = session.ui.confirm(question, on: form.window) { [weak self, weak window = form.window] choice in
            answer(choice == .confirmed && window != nil && self?.form?.window === window)
        }
        if prompt == nil { answer(false) }
    }

    /// Shows `controller` as the sheet of the form `kind`, named `title`, built for the session of `ui`'s account, and
    /// replaces the form shown before. Without `title` the controller names itself: the authentication stage and Sign In
    /// Again take their page's title, which follows the page. The sheet goes on `parent`'s topmost sheet, or on the main
    /// window's, as Slack opens its dialogs over the window and DESIGN.md 3.30.1 makes a form, its progress or an
    /// authentication stage a sheet [C67]. It is never a window of its own: the sheet draws no title bar and no window
    /// buttons, since the form draws its own title and close (or Cancel), and its title names it for VoiceOver. It is one
    /// of the account's sheets and ends when the account leaves. Once the account left, nothing opens and the form shown
    /// before stays.
    func present(
        _ kind: PresentedFormKind, titled title: String? = nil, in ui: AccountUIScope, controller: NSViewController, on parent: NSWindow? = nil,
        onClose: (() -> Void)? = nil
    ) {
        if ui.isLive {
            // A password or sign-in sheet another form replaces is answered Cancel first: closing it alone left its
            // operation waiting for an answer nobody could give, and every later prompt of the account unshown (the
            // fourth audit's S-B1). The operation then ends cancelled and its pane says so.
            if case .authentication(let stages)? = form?.kind {
                stages.cancel()
            }
            closeForm(presentingHeld: false)
        }
        let sheet = kind.isSignInPage ? FormHosting.dialogWindow(controller) : Self.formSheet(for: controller, titled: title)
        if case .setStatus = kind, let host = controller as? any SwiftUISheetSizing {
            sheet.centeredSize = host.sheetFittingSize
        }
        let holder = Self.topmostSheet(of: parent ?? window)
        let presentation = ui.attach(sheet, to: holder, as: .form) { [weak self, weak sheet] in
            if let sheet, self?.form?.window === sheet {
                self?.form = nil
                onClose?()
                self?.presentHeldStage()
            }
        }
        guard let presentation else {
            return
        }
        form = PresentedForm(kind: kind, window: sheet, parent: holder, account: ui.account, presentation: presentation, onClose: onClose)
        statistics.formsPresented += 1
    }

    /// The sheet window of a form: `controller` at the size it asks for, named `title` (or, without one, as the
    /// controller names itself), its content under a hidden, transparent title bar without the close, minimise and zoom
    /// buttons, so nothing but the form draws (the details sheet's recipe, C67). The sheet's title is bound to the
    /// controller's, so the form is titled in one place.
    static func formSheet(for controller: NSViewController, titled title: String?) -> SheetWindow {
        if let title {
            controller.title = title
        }
        let sheet = SheetWindow(fitting: controller)
        let size = sheet.contentRect(forFrameRect: sheet.frame).size
        sheet.styleMask = [.titled, .fullSizeContentView]
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.isReleasedWhenClosed = false
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            sheet.standardWindowButton(button)?.isHidden = true
        }
        sheet.setContentSize(size)
        if controller is CreateRoomSheetController {
            sheet.centeredSize = size
            sheet.usesSlackOverlay = true
        }
        if controller is InviteSheetController {
            sheet.centeredSize = size
        }
        if let editor = controller as? SettingsEditSheet {
            sheet.centeredSize = size
            sheet.canClose = { [weak editor] in editor?.sheet?.close.isEnabled != false }
        }
        return sheet
    }

    /// The sheet a new sheet goes on: `window`'s topmost attached sheet (the details sheet a form opened from), or
    /// `window` itself while it has none.
    static func topmostSheet(of window: NSWindow?) -> NSWindow? {
        var holder = window
        while let sheet = holder?.attachedSheet {
            holder = sheet
        }
        return holder
    }

    /// Shows the room `model` created once it reaches `created`, and closes its window.
    private func follow(_ model: CreateRoomModel, of session: AccountSession, isSpace: Bool) {
        let state = withObservationTracking {
            model.state
        } onChange: { [weak self, weak model, weak session] in
            MainActor.assumeIsolated {
                guard let self, let model, let session else {
                    return
                }
                self.tasks.onNextTurn { [weak self, weak model, weak session] in
                    guard let self, let model, let session else {
                        return
                    }
                    self.follow(model, of: session, isSpace: isSpace)
                }
            }
        }
        guard case .created(let room) = state, case .createRoom(let shown) = form?.kind, shown === model else {
            return
        }
        closeForm()
        closeRoomBrowser()
        if isSpace {
            session.show(room, anchor: .liveEnd, thread: .main, focusConversation: true)
        } else {
            session.showCreatedRoom(room, direct: false, place: model.submittedPlace, heading: model.submittedHeading)
        }
        parts.recording.record(.navigated(.room(session.surface.key, room)))
    }

    // MARK: Text size

    /// View › Bigger and Smaller.
    private func stepTextSize(_ direction: TextSizeDirection) {
        guard case .size(let size) = TextSizeSteps.step(from: textLayout.style.textSize, direction) else {
            return
        }
        applyTextSize(size)
    }

    /// Restyles the timeline in `appearance` when the window's appearance changes between light and dark, so the ink
    /// the text layout bakes into the lines follows it; the shown room's rows are prepared again.
    func followAppearance(_ appearance: Appearance) {
        guard textLayout.style.appearance != appearance else {
            return
        }
        textLayout.restyle(.transcript(textSize: textLayout.style.textSize, appearance: appearance))
        timeline.restyleAppearance()
        threadCard.timeline.restyleAppearance()
    }

    /// Restyles and persists the size. The mounted transcript observes the style and replaces its measured rows in place.
    func applyTextSize(_ size: TextSize) {
        parts.preferences.textSize = size
        textLayout.restyle(.transcript(textSize: size, appearance: textLayout.style.appearance))
        refreshActivityStyle()
        pane.composerSurface.setTextSize(size.points)
        threadCard.composerSurface.setTextSize(size.points)
        pane.inlineEditor?.composer.textView.setTextSize(size.points)
        threadCard.inlineEditor?.composer.textView.setTextSize(size.points)
        timeline.inlineEditorHeightChanged()
        threadCard.timeline.inlineEditorHeightChanged()
        settingsValuesChanged()
    }

    // MARK: Help

    /// The Fabric surface that can host a utility while no inline modal or macOS panel is active.
    private var utilityParent: NSWindow? {
        guard !shell.field.showsModal, let parent = Self.topmostSheet(of: window) else { return nil }
        return parent is ShellWindow || parent is SheetWindow ? parent : nil
    }

    /// Whether menu commands can open a utility on the current Fabric window.
    var canShowUtility: Bool { utilityParent != nil }

    /// Opens an app-owned utility over the main window's active dialog, reopening the main window when needed.
    @discardableResult
    func showUtility(_ dialog: SheetWindow, as surface: PresentedSurface? = nil, onEnd: (() -> Void)? = nil) -> Bool {
        guard let main = window, let parent = utilityParent else { return false }
        if case .onScreen = parts.presentation, !main.isVisible || main.isMiniaturized { bringForward() }
        if dialog.presentedOver != nil {
            if case .onScreen = parts.presentation { Self.topmostSheet(of: dialog)?.makeKeyAndOrderFront(nil) }
            return true
        }
        parts.presentation.attach(dialog, to: parent, as: surface) { onEnd?() }
        return true
    }

    /// Help › Fabric Help and Keyboard Shortcuts: Slack's shortcuts pane in the right card, or, while it shows, the card
    /// closed, as Slack's ⌘/ toggles its pane.
    private func openHelp() {
        if inspector.content == .shortcuts, split.isRightCardShown {
            closeRightCard()
            return
        }
        statistics.helpOpened += 1
        let panel = ShortcutPanelController()
        inspect(.shortcuts, controller: panel)
        if inspector.shown === panel {
            window?.makeFirstResponder(panel.field)
        }
    }
}

/// A form shown as a sheet on the window.
package struct PresentedForm {
    /// Which form.
    package let kind: PresentedFormKind
    /// Its sheet's window.
    package let window: NSWindow
    /// The window the sheet is on: the main window, a sheet on it, or the Settings window; nil while there is none (a
    /// window under test that has no window).
    package let parent: NSWindow?
    /// The account whose session the form acts through: the form closes when that account leaves (3.19).
    package let account: AccountKey
    /// Its registration with the account's scope, which closes it when the account leaves.
    let presentation: AccountPresentation
    /// Releases a flow owned by the composition when this sheet goes away.
    let onClose: (() -> Void)?

    /// The window the sheet is on; the same as `parent`.
    package var sheetParent: NSWindow? { parent }
}

/// An operation's password sheet waiting for a form holding what the person typed to close (S-B1).
package struct HeldStage {
    /// The stage the operation waits on.
    package let stages: UIAStageModel
    /// The account it asks for; weak, so an account that left drops it.
    package private(set) weak var session: AccountSession?

    /// `stages` of `session`.
    init(stages: UIAStageModel, session: AccountSession) {
        self.stages = stages
        self.session = session
    }
}

/// The forms the window presents.
package enum PresentedFormKind {
    /// File › New Room.
    case createRoom(CreateRoomModel)
    /// Room Info › Invite People.
    case invite(InviteModel)
    /// Add a topic from the start of a conversation.
    case roomTopic(SettingsEditSheet)
    /// Room Info › Report Room, a profile's Report User.
    case report(ReportModel)
    /// An operation that waits for the user's authentication.
    case authentication(UIAStageModel)
    /// Signing in again as the same user and device.
    case reauthentication(ReauthenticationModel)
    /// Adding an account while keeping the initiating account's conversation mounted.
    case addAccount(SignInModel)
    /// A conversation's Activity sheet (DESIGN 3.8.8.5).
    case activityLines(ConversationActivityModel, room: RoomId)
    /// The packs the account uses in all conversations (DESIGN.md C57 "Manage Packs…").
    case managePacks
    /// The account's Contact Server Support sheet.
    case serverSupport(ServerSupportSheetModel)
    /// An encryption input sheet (Enter Recovery Key…, Import Keys…, Set Up Recovery…) opened from an unreadable message's
    /// fix or the foot's reminder.
    case encryption(EncryptionSheet)
    /// The progress and result of the action an encryption sheet began (a new recovery key among them), over the window
    /// where it began (C-429).
    case encryptionProgress
    /// Tags › New Tag… of a conversation (DESIGN 3.4.6).
    case newTag(room: RoomId)
    /// Local review of a draft from a conversation the account no longer belongs to.
    case reviewDraft(RoomId)
    /// Slack's Set a status dialog.
    case setStatus

    /// What quitting with the form open loses, said as the question over it says it (`FabricApplication`), or nil when
    /// it loses nothing (an Activity sheet, Manage Packs, an encryption or server-support sheet), so a quit takes it down without
    /// asking.
    @MainActor var lossAtQuit: String? {
        switch self {
        case .createRoom: AppCopy.quitLosesNewRoom
        case .invite: AppCopy.quitLosesInvitations
        case .roomTopic(let editor): editor.edited.topic == editor.model.settingsShown.topic ? nil : AppCopy.quitLosesTopic
        case .report: AppCopy.quitLosesReport
        case .authentication, .reauthentication, .addAccount: AppCopy.quitCancelsAuthentication
        case .activityLines, .managePacks, .encryption, .encryptionProgress, .serverSupport, .newTag, .setStatus, .reviewDraft: nil
        }
    }

    /// Whether the form holds what the person typed or chose and would lose it if closed under them (New Room, Invite
    /// People, Report), or shows what they must not miss (a new recovery key, C-429): another sheet waits for it instead
    /// of closing it (S-B1).
    var holdsTypedText: Bool {
        switch self {
        case .createRoom, .invite, .roomTopic, .report, .addAccount, .encryptionProgress: true
        case .authentication, .reauthentication, .activityLines, .managePacks, .encryption, .serverSupport, .newTag, .setStatus, .reviewDraft: false
        }
    }

    /// Whether the form is a sign-in page (an authentication stage, re-authentication), whose sheet takes the size the
    /// page asks for (`FormHosting.dialogWindow`).
    var isSignInPage: Bool {
        switch self {
        case .authentication, .reauthentication, .addAccount:
            true
        default:
            false
        }
    }
}

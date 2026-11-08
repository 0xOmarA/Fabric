package import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricRuntime
internal import FabricSearch
internal import FabricSync
internal import FabricTextLayout
package import FabricUI
internal import FabricStore
internal import FabricStrings
internal import os

/// Fabric's menu commands of the main window (ES 1.8.8): each one is enabled exactly when it can act on what the window
/// shows, and carries out its effect through the shown account's surface: navigation reads the store, room commands are
/// recorded in the account's inbox, forms and the inspector are views over FabricUI's models.
///
/// | Command | Enabled when | Effect |
/// |---------|--------------|--------|
/// | New Message, New Group or Room, Browse Public Rooms, Search, Show Details | an account is shown and not locked (and, for Details, the conversation shown has details or they are open) | the person prompt and `sync.openDM`; the create-room and directory forms; the search pane; the switcher; the inspector shown or hidden |
/// | Threads, Members, Room Info, Mark as Read, Leave, Jump to First Unread | a room is shown and the account is not locked (for Room Info, the conversation has details) | the inspector's thread list, member list or room settings; `sync.markRoomRead`; `sync.membership` leave after confirming; the timeline at the first unread event |
/// | Reply, Reply in Thread, React | the selected row of the card with focus offers it (the thread card's rows offer no Reply in Thread) and the account is not locked (the rows are under the locked page, DESIGN.md 3.20.6) | that card's composer's reply; a reaction chosen from the quick reactions |
/// | Back, Forward | the history has a room that way and the account is not locked | the room shown before or after |
/// | Previous/Next Room, Previous/Next Unread | the list has such a room that way and the account is not locked | that room, focus kept in the list |
/// | Space 1 to 9 | the rail has that many spaces and the account is not locked | the list filtered to the space |
/// | Pin, Low Priority, Alerts, Start Voice Call, Start Video Call | the conversation menu's rules and the account is not locked | the tag or rule changed; a call placed |
///
/// While the account is locked the list and the conversation are hidden under the locked views (DESIGN.md 3.20.6), so
/// no command acts on them: nothing is queued while locked, and no conversation the user cannot see is left, marked or
/// called.
/// | Bigger, Smaller, Actual Size | the size can move that way | the timeline restyled at the new size, kept in the window's preferences |
/// | Help | always | the Help window |
extension MainWindowController: MenuCommandHandling {
    /// The reactions Room › React offers, most used first, each as an annotation key carries it: a single code point with
    /// an emoji presentation sequence ends with U+FE0F (`ReactionKey.outgoing`, `m.reaction`'s schema).
    package static let quickReactions = ["👍", "❤", "😂", "😮", "😢", "🎉"].map(ReactionKey.outgoing)

    /// Whether `command` applies now.
    package func canPerform(_ command: MenuCommand) -> Bool {
        switch command {
        case .settings, .exportLogs, .reportProblem, .showMainWindow, .toggleSidebar, .help:
            true
        case .jumpToLatest:
            timeline.model != nil && lockedSlots.state == .active
        case .newMessage, .newRoom, .createSpace, .joinRoom:
            session != nil && lockedSlots.state == .active
        case .searchAllRooms, .search, .home, .directMessages:
            session != nil && lockedSlots.state == .active
        case .toggleCompactRows:
            session != nil
        case .findInConversation:
            session?.shownRoom != nil && lockedSlots.state == .active && conversationHasMessages
        case .toggleInspector:
            offersDetails && lockedSlots.state == .active
        case .roomInfo:
            showsConversationWithDetails && lockedSlots.state == .active
        case .threads, .members:
            session?.shownRoom != nil && lockedSlots.state == .active
        case .markAsRead, .leaveRoom, .jumpToFirstUnread:
            session?.shownRoom != nil && lockedSlots.state == .active
        case .bigger:
            TextSizeSteps.step(from: textLayout.style.textSize, .bigger) != .atLimit
        case .smaller:
            TextSizeSteps.step(from: textLayout.style.textSize, .smaller) != .atLimit
        case .actualSize:
            textLayout.style.textSize != .standard
        case .back:
            lockedSlots.state == .active && history.canStep(.back)
        case .forward:
            lockedSlots.state == .active && history.canStep(.forward)
        case .previousRoom:
            lockedSlots.state == .active && traversal(.previous, rooms: .any) != .none
        case .nextRoom:
            lockedSlots.state == .active && traversal(.next, rooms: .any) != .none
        case .previousUnread:
            lockedSlots.state == .active && traversal(.previous, rooms: .unread) != .none
        case .nextUnread:
            lockedSlots.state == .active && traversal(.next, rooms: .unread) != .none
        case .space(let slot):
            lockedSlots.state == .active && (session?.rail.displayed.count ?? 0) >= slot.rawValue
        case .reply:
            lockedSlots.state == .active && selectedRowOffers(.reply)
        case .replyInThread:
            lockedSlots.state == .active && selectedRowOffers(.replyInThread)
        case .react:
            lockedSlots.state == .active && selectedRowOffers(.react)
        case .startVoiceCall, .startVideoCall, .shareMyScreen:
            lockedSlots.state == .active && canPerformCall(command)
        case .showCallWindow:
            canPerformCall(command)
        case .togglePin, .toggleLowPriority, .toggleAlerts:
            lockedSlots.state == .active && menuRules.isEnabled(command)
        }
    }

    /// Carries out `command`.
    package func perform(_ command: MenuCommand) {
        guard canPerform(command) else {
            return
        }
        switch command {
        case .settings: openSettings(settingsModel.pane)
        case .exportLogs, .reportProblem: presentExportLogs()
        case .showMainWindow: showWindow(nil)
        case .toggleSidebar: split.toggleSidebar(nil)
        case .toggleCompactRows:
            parts.preferences.compactRows.toggle()
            applyRowDensity()
        case .jumpToLatest: timeline.jumpToLatest(nil)
        case .newMessage: askForNewMessage()
        case .newRoom: presentCreateRoom(isSpace: false)
        case .createSpace: presentCreateRoom(isSpace: true)
        case .joinRoom: presentDirectory()
        case .searchAllRooms: showSearch()
        case .search:
            toolbar.scopeSearch(.account)
            focus.focus(.searchField)
        case .findInConversation: findInConversation()
        case .home: session?.chooseScope(.all)
        case .directMessages: session?.chooseView(.directMessages)
        case .toggleInspector: toggleDetails()
        case .togglePin: togglePin()
        case .toggleLowPriority: toggleLowPriority()
        case .toggleAlerts: toggleAlerts()
        case .threads: showThreads()
        case .members: showMembers()
        case .roomInfo: openConversationDetails()
        case .markAsRead: markShownRoomRead()
        case .leaveRoom: leaveShownRoom()
        case .jumpToFirstUnread: jumpToFirstUnread()
        case .bigger: stepTextSize(.bigger)
        case .smaller: stepTextSize(.smaller)
        case .actualSize: applyTextSize(.standard)
        case .back: step(.back)
        case .forward: step(.forward)
        case .previousRoom: traverse(.previous, rooms: .any)
        case .nextRoom: traverse(.next, rooms: .any)
        case .previousUnread: traverse(.previous, rooms: .unread)
        case .nextUnread: traverse(.next, rooms: .unread)
        case .space(let slot): session?.selectSpace(slot)
        case .reply: messageTimeline.replyToMessage(nil)
        case .replyInThread: messageTimeline.replyInThread(nil)
        case .react: messageTimeline.reactToMessage(nil)
        case .help: openHelp()
        case .startVoiceCall, .startVideoCall, .shareMyScreen, .showCallWindow: performCall(command)
        }
    }

    /// Whether `command`'s item is checked: Use Compact Rows while the rows are compact.
    package func isChecked(_ command: MenuCommand) -> Bool {
        command == .toggleCompactRows && parts.preferences.compactRows
    }

    /// Shows the shown account's rows at the density the preferences hold (View › Use Compact Rows).
    func applyRowDensity() {
        session?.list.setDensity(parts.preferences.compactRows ? .compact : .standard)
    }

    // MARK: Navigation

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
        guard let session, case .room(let room, let section) = traversal(step, rooms: rooms) else {
            return
        }
        session.list.select(room, in: section)
        session.open(room, origin: .keyboard)
    }

    /// Go › Back and Forward: the room shown before or after, in its account.
    private func step(_ direction: HistoryDirection) {
        guard case .moved(let entry) = history.step(direction) else {
            return
        }
        show(entry.room, of: entry.account, anchor: .liveEnd, thread: .main, record: .room(entry.account, entry.room))
    }

    /// Go › Jump to First Unread: the shown room at its first event after the read position.
    private func jumpToFirstUnread() {
        guard let session, let room = session.shownRoom else {
            return
        }
        let actions = session.actions
        tasks.spawn { [weak self, weak session] in
            let first = await actions.firstUnread(in: room)
            guard case .event(let event) = first, let session, session.shownRoom == room else {
                return
            }
            session.show(room, anchor: .around(event), thread: .main)
            self?.parts.recording.record(.navigated(.event(session.surface.key, room, event)))
        }
    }

    // MARK: Room commands

    /// Whether the keyboard-selected row of the card with focus offers `action`.
    private func selectedRowOffers(_ action: TimelineRowAction) -> Bool {
        let timeline = messageTimeline
        let row = timeline.table.selectedRow
        guard let model = timeline.model, timeline.displayed.indices.contains(row) else {
            return false
        }
        return TimelineRowAction.available(
            for: timeline.displayed[row], capabilities: model.capabilities.current, room: .read(model.roomCapabilities.current), thread: model.key.thread)
            .contains(action)
    }

    /// The timeline the message commands act on: the thread card's while focus is inside the open card, the
    /// conversation's otherwise.
    var messageTimeline: TimelineViewController {
        guard case .thread = inspector.content, split.isRightCardShown, let focused = window?.firstResponder as? NSView,
            focused.isDescendant(of: threadCard.view)
        else {
            return timeline
        }
        return threadCard.timeline
    }

    /// Room › React (and the row's React action): asks for the reaction, then toggles it (`RoomActions.toggleReaction`): a
    /// key the user already gave is taken back, any other is sent as an annotation, never twice.
    func react(to event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        parts.prompts.chooseReaction(from: Self.quickReactions, on: window) { [weak self] choice in
            guard case .chosen(let key) = choice else {
                return
            }
            self?.tasks.spawn {
                do {
                    try await actions.toggleReaction(on: event, in: timeline.room, key: key)
                } catch {
                    Log.ui.error("a reaction could not be recorded: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// Room › Mark as Read.
    private func markShownRoomRead() {
        guard let session, let room = session.shownRoom else {
            return
        }
        let actions = session.actions
        tasks.spawn {
            do {
                try await actions.markRead(room)
            } catch {
                Log.ui.error("mark as read could not be recorded: \(String(describing: error), privacy: .public)")
            }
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
        let question = Confirmation(message: AppCopy.leaveQuestion, detail: AppCopy.leaveDetail, confirmTitle: AppCopy.leaveConfirm)
        parts.prompts.confirm(question, on: window) { [weak self, weak session] answer in
            guard case .confirmed = answer, let session else {
                return
            }
            let actions = session.actions
            self?.tasks.spawn { [weak self, weak session] in
                let end: DepartureEnd
                do {
                    end = try await actions.leave(room)
                } catch {
                    Log.ui.error("a leave could not be recorded: \(String(describing: error), privacy: .public)")
                    self?.parts.prompts.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                    return
                }
                switch end {
                case .left:
                    if let session, session.shownRoom == room {
                        session.showNoRoom()
                    }
                    if self?.inspector.content.room == room {
                        self?.clearInspector()
                    }
                case .refused(let refusal):
                    self?.parts.prompts.inform(AppCopy.departureRefused(refusal, of: .leave), on: self?.window)
                case .stoppedWaiting:
                    break
                }
            }
        }
    }

    /// File › New Message: asks for the person, then writes to them.
    private func askForNewMessage() {
        guard let session, offered(.startDirectChat, in: session) else {
            return
        }
        parts.prompts.askForPerson(on: window) { [weak self, weak session] answer in
            guard case .person(let user) = answer, let session else {
                return
            }
            self?.openDirectMessage(with: user, in: session)
        }
    }

    /// Records `sync.openDM` with `user` and shows the chat once the server made it, unless the user moved to another room
    /// meanwhile (File › New Message, a profile's Send Message).
    func openDirectMessage(with user: UserId, in session: AccountSession) {
        guard offered(.startDirectChat, in: session) else {
            return
        }
        let shownBefore = session.shownRoom
        let follower = IntentFollower(readers: session.surface.readers, feed: session.surface.feed)
        let actions = session.actions
        tasks.spawn { [weak self, weak session] in
            let intent: IntentID
            do {
                intent = try await actions.openDirectMessage(with: user)
            } catch {
                Log.ui.error("a direct chat could not be recorded: \(String(describing: error), privacy: .public)")
                return
            }
            guard case .created(let room) = await follower.createdRoom(of: intent), let session, session.shownRoom == shownBefore else {
                return
            }
            session.show(room, anchor: .liveEnd, thread: .main)
            self?.parts.recording.record(.navigated(.room(session.surface.key, room)))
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
        sideCard.header.show(title: Self.sideCardTitle(of: content), subtitle: content.room == nil ? nil : header.content?.name)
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
        case .empty, .roomInfo: L10n.sideCardDetails()
        case .members: L10n.sideCardMembers()
        case .threads: L10n.sideCardThreads()
        case .search: L10n.sideCardSearch()
        case .profile: L10n.sideCardProfile()
        case .thread: L10n.threadCardTitle()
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
                room: room, reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler, loading: session.surface.memberLoading))
        inspect(.members(room), controller: members)
    }

    /// View › Threads: the shown room's threads, with the server's thread list fetched through the lease; choosing one
    /// opens it in the thread card, which takes the list's place beside the conversation (DESIGN.md 3.9).
    private func showThreads() {
        guard let session, let room = session.shownRoom else {
            return
        }
        let conversation = TimelineKey(account: session.surface.key, room: room, thread: .main)
        let threads = ThreadListViewController(scheduler: scheduler, locale: parts.locale) { [weak self] root in
            self?.openThread(root, in: conversation)
        }
        threads.show(
            ThreadListModel(
                room: room,
                own: OwnDevice(user: session.surface.account.userId, device: session.surface.account.deviceId, account: session.surface.key),
                reader: session.surface.readers, feed: session.surface.feed,
                scheduler: scheduler, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale), history: session.surface.threads,
                events: session.surface.events))
        inspect(.threads(room), controller: threads)
    }

    /// The revision 2 room info in the right card: the shown room's settings form, read from the store, below the room's
    /// other forms. No control of the window opens it any more (the details took its place, 3.13); its forms' wiring is
    /// still exercised through it.
    package func showRoomInfo() {
        guard let session, let room = session.shownRoom else {
            return
        }
        let forms = session.surface.forms
        let admin = session.surface.admin
        tasks.spawn { [weak self, weak session] in
            let reading = await forms.currentSettings(of: room)
            let joinRules = await forms.joinRules(of: room)
            let isSpace = await admin.isSpace(room)
            guard let self, let session, session.shownRoom == room else {
                return
            }
            let form: RoomInfoSettings =
                switch reading {
                case .settings(let settings):
                    .form(
                        RoomSettingsModel(
                            room: room, settings: settings, joinRules: joinRules, editor: forms.settings, capabilities: session.capabilities, time: parts.time))
                case .unavailable: .unavailable
                }
            let actions = RoomInfoActions(
                invite: { [weak self] room in self?.presentInvite(to: room) }, gallery: { [weak self] room in self?.showGallery(of: room) },
                report: { [weak self] room in self?.presentReport(.room(room)) }, explore: { [weak self] space in self?.presentSpaceExplorer(of: space) })
            let buttons = RoomInfoButton.offered(by: session.capabilities.current, isSpace: isSpace)
            self.inspect(.roomInfo(room), controller: RoomInfoController(room: room, buttons: buttons, settings: form, actions: actions))
        }
    }

    /// Edit › Find › Find in Conversation and the header's Find: the toolbar's search field scoped to the shown
    /// conversation, focused (3.6.1).
    private func findInConversation() {
        guard let room = session?.shownRoom else {
            return
        }
        toolbar.scopeSearch(.conversation(room.rawValue, name: header.content?.name ?? room.rawValue))
        focus.focus(.searchField)
    }

    /// Whether the shown conversation's messages can be searched: it is joined or held (an invite or a preview has none
    /// stored).
    private var conversationHasMessages: Bool {
        switch conversation {
        case .joined, .held: true
        case .invited, .none: false
        }
    }

    /// The toolbar's search field was submitted: the results of `text` in `scope` in the right card.
    func runSearch(_ text: String, scope: ToolbarSearchScope) {
        guard canPerform(.searchAllRooms) else {
            return
        }
        let searched: SearchScope
        switch scope {
        case .account:
            searched = .account
        case .conversation(let id, _):
            guard let room = try? RoomId(id) else {
                return
            }
            searched = .rooms(SearchRooms(single: room))
        }
        showSearch()
        (inspector.shown as? SearchPaneController)?.search(for: text, scope: searched)
    }

    /// The search pane in the right card, focus in its field (the results of the toolbar's search field).
    private func showSearch() {
        guard let session else {
            return
        }
        if case .search = inspector.content, let pane = inspector.shown as? SearchPaneController {
            split.showRightCard(true)
            pane.focusField(in: window)
            return
        }
        let results = SearchResultsViewController(account: session.surface.key, scheduler: scheduler) { [weak self] destination in
            self?.navigate(to: destination)
        }
        let readers = session.surface.readers
        let server: SearchServerSide =
            switch session.capabilities.availability(of: .serverSearch) {
            case .offered:
                .available(ServerSearchSession(readers: readers, source: session.surface.serverSearch, plaintext: DecryptedPayloadSearchSource()))
            case .needsFullAccount, .notOfferedByServer: .localOnly
            }
        let model = SearchModel(session: session.surface.searches.messageSession(), server: server)
        let pane = SearchPaneController(model: model, results: results)
        inspect(.search, controller: pane)
        pane.focusField(in: window)
    }

    // MARK: Forms

    /// File › New Group or Room (and Create Space… when `isSpace`): the stepped sheet in its own window, offering what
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
        let name = session.rail.displayed.firstIndex { $0.id == space }.flatMap(session.rail.title(at:)) ?? ""
        tasks.spawn { [weak self, weak session] in
            guard let session else {
                return
            }
            let mayAddRooms = await session.surface.forms.mayAddRooms(to: space)
            guard let self, self.session === session else {
                return
            }
            self.openCreateRoom(
                NewRoomContext(space: ScopeSpace(id: space, name: name, mayAddRooms: mayAddRooms), isGuest: isGuest, isSpace: isSpace, server: server), in: session)
        }
    }

    /// Shows New Group or Room's sheet opened in `context` for `session`'s account, its People step suggesting the
    /// people the account's people search finds (DC 14.6).
    private func openCreateRoom(_ context: NewRoomContext, in session: AccountSession) {
        let model = CreateRoomModel(creator: session.surface.forms.creator, offer: session.creationOffer, time: parts.time)
        let people = PeopleSuggestionsModel(finder: session.surface.admin.people(for: session.capabilities.current), time: parts.time)
        present(.createRoom(model), controller: FormHosting.createRoom(model, context: context, people: people) { [weak self] in self?.closeForm() })
        follow(model, of: session)
    }

    /// File › Join Room: the directory in its own window; joined rooms appear in the list once a sync carries them. The
    /// address band's Open closes it and opens the room it names through the window's one link path: the conversation
    /// when the account is in it, else its preview (DESIGN.md 3.16.1).
    private func presentDirectory() {
        guard let session else {
            return
        }
        let model = DirectoryModel(directory: session.surface.forms.rooms(access: session.capabilities.current.tokenAccess), capabilities: session.capabilities, time: parts.time)
        let account = session.surface.key
        let controller = FormHosting.directory(
            model, server: session.surface.account.userId.server.rawValue,
            open: { [weak self] link in
                self?.closeForm()
                self?.navigate(to: .link(account, link))
            },
            close: { [weak self] in self?.closeForm() })
        present(.directory(model), controller: controller)
    }

    /// Shows `controller` as the window of the form `kind`, replacing the form shown before.
    func present(_ kind: PresentedFormKind, controller: NSViewController) {
        form?.window.close()
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        form = PresentedForm(kind: kind, window: window)
        statistics.formsPresented += 1
        if case .onScreen = parts.presentation {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Shows the room `model` created once it reaches `created`, and closes its window.
    private func follow(_ model: CreateRoomModel, of session: AccountSession) {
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
                    self.follow(model, of: session)
                }
            }
        }
        guard case .created(let room) = state, case .createRoom(let shown) = form?.kind, shown === model else {
            return
        }
        form?.window.close()
        form = nil
        session.show(room, anchor: .liveEnd, thread: .main)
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
        textLayout.restyle(StyleSheet(textSize: textLayout.style.textSize, appearance: appearance))
        guard let model = timeline.model, let session else {
            return
        }
        timeline.hide()
        timeline.show(model, history: session.surface.pagination)
    }

    /// Restyles the timeline at `size` and keeps it in the window's preferences; the shown room's rows are measured again
    /// at the new size (cached layouts are keyed by the old style and never reused).
    func applyTextSize(_ size: TextSize) {
        parts.preferences.textSize = size
        textLayout.restyle(StyleSheet(textSize: size, appearance: textLayout.style.appearance))
        settingsValuesChanged()
        guard let model = timeline.model, let session else {
            return
        }
        timeline.hide()
        timeline.show(model, history: session.surface.pagination)
    }

    // MARK: Help

    /// Help › Fabric Help.
    private func openHelp() {
        let controller = help ?? HelpWindowController(menu: MainMenuBuilder.build().menu)
        help = controller
        statistics.helpOpened += 1
        if case .onScreen = parts.presentation {
            controller.showWindow(nil)
        }
    }
}

/// A form shown in its own window.
package struct PresentedForm {
    /// Which form.
    package let kind: PresentedFormKind
    /// Its window.
    package let window: NSWindow
}

/// The forms the window presents.
package enum PresentedFormKind {
    /// File › New Room.
    case createRoom(CreateRoomModel)
    /// File › Join Room.
    case directory(DirectoryModel)
    /// Room Info › Invite People.
    case invite(InviteModel)
    /// Room Info › Report Room, a profile's Report User.
    case report(ReportModel)
    /// Room Info › Explore Space.
    case spaceExplorer(SpaceExplorerModel)
    /// An operation that waits for the user's authentication.
    case authentication(UIAStageModel)
    /// Signing in again as the same user and device.
    case reauthentication(ReauthenticationModel)
}

/// A controller showing one line of text (a state in place of a form).
final class StatusLineController: NSViewController {
    /// The line.
    private let text: String

    /// A controller showing `text`.
    init(text: String) {
        self.text = text
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The label.
    override func loadView() {
        let label = NSTextField(wrappingLabelWithString: text)
        label.alignment = .center
        label.textColor = LegacyStyle.color(.secondaryLabel)
        view = label
    }
}
